package netdisk

import (
	"context"
	"path"
	"strings"

	"github.com/GopeedLab/gopeed/internal/controller"
	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

// A share may be the current user's own file. Never use browser-provided uk
// or a matching filename alone to select a personal file. A nil result means
// the normal share/consent rules still apply.
func (p *baiduProvider) ownedOriginal(ctx context.Context, c *APIClient, ss *Session, src model.Source, f model.File, owner string) (*Download, error) {
	if ss == nil || src.ShareID == "" {
		return nil, nil
	}
	remote := f.Meta["remote_path"]
	// Browser handoffs can supply a selected file without its server path.
	// Recover that path only from the same share and exact file ID.
	if owner == "" || (remote == "" && !baiduCookieAuth(c)) {
		fresh := &Session{}
		root := src
		root.ParentID = ""
		if _, err := p.List(ctx, c, fresh, root, ""); err != nil {
			return nil, err
		}
		owner = fresh.Capture.Share["uk"]
		if remote == "" {
			remote = fresh.Capture.Share["baidu_path."+f.ID]
		}
	}
	if owner == "" || strings.Trim(owner, "0123456789") != "" {
		return nil, nil
	}
	account := ss.Capture.AccountID
	if !ss.IdentityVerified {
		if !baiduCookieAuth(c) {
			return nil, nil
		}
		verified, err := p.VerifyAccount(ctx, c, ss)
		if err != nil {
			return nil, err
		}
		account = verified.AccountID
	}
	if owner != account {
		return nil, nil
	}
	if sessionValue(ss, "access_token", "accessToken", "baidu_access_token") == "" && baiduCookieAuth(c) {
		return p.webFileMetadata(ctx, c, ss, f, remote)
	}
	mismatch := Fail("file_mismatch", "这是当前账号的百度分享，但未能核对个人盘原文件，请刷新文件列表后重试")
	if !path.IsAbs(remote) || path.Clean(remote) != remote || path.Base(remote) != f.Name {
		return nil, mismatch
	}
	personal := model.Source{Provider: "baidu", URL: "https://pan.baidu.com/disk/home", ParentID: path.Dir(remote)}
	cursor := ""
	for page := 0; page < 100; page++ {
		l, err := p.List(ctx, c, ss, personal, cursor)
		if err != nil {
			return nil, err
		}
		for _, original := range l.Files {
			if original.ID != f.ID {
				continue
			}
			if original.IsDir || original.Meta["remote_path"] != remote || original.Name != f.Name || original.Size != f.Size ||
				!sameBaiduDigest(f.Hash, original.Hash) {
				return nil, mismatch
			}
			return p.Resolve(ctx, c, ss, personal, f)
		}
		if l.NextPage == "" {
			break
		}
		cursor = l.NextPage
	}
	return nil, mismatch
}

func sameBaiduDigest(expected, actual string) bool {
	if expected == "" || strings.EqualFold(expected, actual) {
		return true
	}
	a, err := BaiduMD5(expected)
	if err != nil {
		return false
	}
	b, err := BaiduMD5(actual)
	return err == nil && a == b
}

type baiduOriginalResolver interface {
	Provider
	ownedOriginal(context.Context, *APIClient, *Session, model.Source, model.File, string) (*Download, error)
}

// A failed manual transfer can mask the original recipe indefinitely. Only
// detach this member after resolving the verified original under its original
// account. Never replay a write, adopt a foreign copy, or erase the old receipt.
func (s *Service) recoverBaiduOriginal(ctx context.Context, ctl *controller.Controller, req *base.Request, e, group *model.ReqExtra, p baiduOriginalResolver) (*Download, error) {
	l := s.deferredLock(group.BatchID)
	select {
	case l <- struct{}{}:
		defer func() { <-l }()
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	s.mu.Lock()
	b, f, err := s.deferredMember(e)
	if err != nil {
		s.mu.Unlock()
		return nil, err
	}
	eligible := func() bool {
		g, r := s.batches[group.BatchID], s.transfers[group.BatchID]
		return b.CopyGroups[f.ID] == group.BatchID && g != nil && g.CopyAccount != "" && g.State == "transfer_failed" &&
			g.OriginalBatch == e.BatchID && g.Source == b.Source && !g.unpersisted && len(g.Copies) == 0 && r != nil && r.State == "transfer_failed" &&
			len(r.PendingTasks) == 0 && len(r.CreatedIDs) == 0 && len(r.Files) == 0 && r.Source == b.Source && r.AccountID == g.AccountID &&
			r.BatchID == group.BatchID && r.Provider == "baidu" && g.TransferAttempts[f.ID] != "retry"
	}
	ok := eligible()
	connID := b.AccountConnectionID
	s.mu.Unlock()
	if !ok {
		return nil, nil
	}
	ss, err := s.recoverySession(ctx, e.Provider, e.SessionID, e.AccountID, connID)
	if err != nil {
		ss, err = s.managedAccountSession(ctx, e, connID, false)
	}
	if err != nil || ss == nil || !ss.IdentityVerified {
		return nil, nil
	}
	client := s.newAPIClientForSession(ctl, req, p.Info(), ss)
	d, err := retryProviderRead(ctx, func() (*Download, error) { return p.ownedOriginal(ctx, client, ss, e.Source, f, "") })
	if err != nil || d == nil {
		return nil, err
	}
	if err := checkRecoveryContext(ctx); err != nil {
		return nil, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.batches[e.BatchID] != b || !eligible() || !s.sessionCurrentLocked(ss) {
		return nil, Fail("invalid_batch", "网盘任务或账号已更新，请重试")
	}
	delete(b.CopyGroups, f.ID)
	if err := s.persistLocked(); err != nil {
		b.CopyGroups[f.ID] = group.BatchID
		return nil, err
	}
	return d, nil
}
