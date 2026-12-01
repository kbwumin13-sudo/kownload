package netdisk

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"slices"
	"time"

	"github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

func baiduCopyAccount(ss *Session) string {
	if ss == nil || ss.Capture.Provider != "baidu" {
		return ""
	}
	for _, name := range []string{"BDUSS", "BDUSS_BFESS"} {
		for _, cookie := range ss.Capture.Cookies {
			if cookie.Name == name && cookie.Value != "" && HostMatches("pan.baidu.com", cookie.Domain) &&
				(cookie.Expires <= 0 || cookie.Expires > float64(time.Now().Unix())) {
				key := sha256.Sum256([]byte("kownload/baidu-copy/" + name + "/" + cookie.Value))
				return hex.EncodeToString(key[:])
			}
		}
	}
	return ""
}

// Only a capture obtained by opening and syncing the exact share may authorize
// a cloud write. A new account may copy shared originals, but may never adopt
// an existing personal copy or cleanup receipt.
func (s *Service) AuthorizeBaiduCopy(sessionID string, tasks []*netdisk.ReqExtra) error {
	if len(tasks) == 0 || tasks[0] == nil {
		return Fail("invalid_batch", "请选择要转存恢复的任务")
	}
	s.mu.Lock()
	defer s.mu.Unlock()

	originalID := tasks[0].BatchID
	original := s.batches[originalID]
	if original == nil || original.OriginalBatch != "" || original.Source.Provider != "baidu" || original.Source.ShareID == "" {
		return Fail("invalid_batch", "此批次无法改用临时转存，请保留原任务")
	}
	ss := s.sessions[sessionID]
	if sessionID == "" {
		// A previously confirmed copy in this exact batch can authorize the
		// remaining explicitly selected files while that login is active.
		var priorAccount string
		for _, id := range original.CopyGroups {
			group := s.batches[id]
			if group == nil || group.OriginalBatch != originalID || group.CopyAccount == "" ||
				(priorAccount != "" && priorAccount != group.CopyAccount) {
				return LoginRequired("百度网盘")
			}
			priorAccount = group.CopyAccount
		}
		if priorAccount != "" {
			ss = s.copySessionLocked(original.Source, priorAccount)
		}
	}
	account := baiduCopyAccount(ss)
	if account == "" || !s.copySessionMatches(ss, original.Source) {
		return LoginRequired("百度网盘")
	}

	files := make([]netdisk.File, 0, len(tasks))
	remaining := make([]string, 0, len(tasks))
	seen := make(map[string]bool, len(tasks))
	var existingID string
	for i, e := range tasks {
		if e == nil {
			return Fail("invalid_batch", "任务不属于此分享的未完成文件")
		}
		b, f, err := s.deferredMember(e)
		if err != nil || b != original || !e.Deferred || seen[f.ID] || !slices.Contains(b.Remaining, f.ID) {
			return Fail("invalid_batch", "任务不属于此分享的未完成文件")
		}
		if s.transfers[originalID] != nil && (b.TransferAttempts == nil ||
			(b.TransferAttempts[f.ID] != "" && b.TransferAttempts[f.ID] != "rejected")) {
			return Fail("transfer_failed", deferredFailureMessage)
		}
		id := b.CopyGroups[f.ID]
		if i > 0 && id != existingID {
			return Fail("invalid_batch", "请选择同一批尚未转存的文件")
		}
		existingID = id
		seen[f.ID] = true
		files = append(files, f)
		remaining = append(remaining, f.ID)
	}
	if existingID != "" {
		group := s.batches[existingID]
		if group == nil || group.OriginalBatch != originalID || group.CopyAccount == "" {
			return LoginRequired("百度网盘")
		}
		if group.CopyAccount != account {
			// A fresh, explicitly selected login can make its own copy when
			// the old account received a definite rejection for these files.
			// Keep the old receipt and directory bound to their original owner.
			r := s.transfers[existingID]
			if sessionID == "" || group.State != "transfer_failed" || len(group.Copies) != 0 || len(group.Files) != len(files) ||
				r == nil || r.BatchID != existingID || r.AccountID != group.AccountID || r.Source != original.Source ||
				r.State != "transfer_failed" || r.FolderID == "" || len(r.CreatedIDs) != 0 || len(r.Files) != 0 || len(r.PendingTasks) != 0 {
				return LoginRequired("百度网盘")
			}
			for _, f := range files {
				if group.TransferAttempts[f.ID] != "rejected" {
					return Fail("transfer_failed", deferredFailureMessage)
				}
			}
		} else if group.State == "transfer_failed" {
			r := s.transfers[existingID]
			_, canContinue := s.providers["baidu"].(transferContinuer)
			if !canContinue || r == nil || r.FolderID == "" {
				return Fail("transfer_failed", deferredFailureMessage)
			}
			oldAttempts := clone(group.TransferAttempts)
			for _, f := range files {
				if group.TransferAttempts[f.ID] != "rejected" || r.PendingTasks[f.ID] != "" {
					continue
				}
				group.TransferAttempts[f.ID] = "retry"
			}
			if err := s.persistLocked(); err != nil {
				group.TransferAttempts = oldAttempts
				return err
			}
			return nil
		} else {
			return nil
		}
	}

	groupID := randomID()
	oldGroups := clone(original.CopyGroups)
	if original.CopyGroups == nil {
		original.CopyGroups = map[string]string{}
	}
	for _, f := range files {
		original.CopyGroups[f.ID] = groupID
	}
	s.batches[groupID] = &deferredBatch{
		Source: original.Source, AccountID: ss.Capture.AccountID, Files: files, Remaining: remaining,
		State: "planned", OriginalBatch: originalID, CopyAccount: account,
	}
	if err := s.persistLocked(); err != nil {
		original.CopyGroups = oldGroups
		delete(s.batches, groupID)
		return err
	}
	return nil
}

// Returns a recipe for the private copy group without modifying the public
// task request, source hash, file identity or save path.
func (s *Service) copyRecoveryExtra(e *netdisk.ReqExtra) (*netdisk.ReqExtra, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	b := s.batches[e.BatchID]
	if b == nil || b.CopyGroups[e.File.ID] == "" {
		return e, nil
	}
	if _, _, err := s.deferredMember(e); err != nil {
		return nil, err
	}
	id := b.CopyGroups[e.File.ID]
	group := s.batches[id]
	if group == nil || group.OriginalBatch != e.BatchID || group.Source != b.Source {
		return nil, Fail("invalid_batch", "临时转存记录与原任务不匹配")
	}
	next := *e
	next.BatchID, next.AccountID = id, group.AccountID
	if group.MemberTransfer {
		next.AccountConnectionID = group.AccountConnectionID
	}
	return &next, nil
}

func (s *Service) recoverySessionForBatch(ctx context.Context, provider, sessionID, account, batchID string, connID ...string) (*Session, error) {
	if err := checkRecoveryContext(ctx); err != nil {
		return nil, err
	}
	s.mu.Lock()
	group := s.batches[batchID]
	if group == nil || group.CopyAccount == "" {
		s.mu.Unlock()
		return s.recoverySession(ctx, provider, sessionID, account, connID...)
	}
	defer s.mu.Unlock()

	if provider != "baidu" || account != group.AccountID || group.CopyAccount == "" {
		return nil, LoginRequired("百度网盘")
	}
	if session := s.copySessionLocked(group.Source, group.CopyAccount); session != nil {
		ss := clone(session)
		ss.Capture.AccountID = group.AccountID
		return ss, nil
	}
	return nil, LoginRequired("百度网盘")
}

func (s *Service) copySessionMatches(ss *Session, source netdisk.Source) bool {
	if ss == nil || !ss.chosenInBrowser || !s.sessionCurrentLocked(ss) || time.Since(ss.CreatedAt) >= 8*time.Hour {
		return false
	}
	src, err := s.Detect(ss.Capture.SourcePage)
	return err == nil && sameSource(src, source)
}

// Called under Service.mu. Other profiles without the same logged-in account
// credential cannot adopt the copies.
func (s *Service) copySessionLocked(source netdisk.Source, account string) *Session {
	var newest *Session
	for _, ss := range s.sessions {
		if !s.copySessionMatches(ss, source) || baiduCopyAccount(ss) != account ||
			(newest != nil && !ss.CreatedAt.After(newest.CreatedAt)) {
			continue
		}
		newest = ss
	}
	return newest
}
