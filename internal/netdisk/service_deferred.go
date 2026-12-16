package netdisk

import (
	"context"
	"errors"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/GopeedLab/gopeed/internal/controller"
	"github.com/GopeedLab/gopeed/internal/transfer"
	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

const deferredFailureMessage = "批次转存未确认完成，副本已保留，请在原账号网盘确认；不会自动重复转存"

// Only public identities are durable. In particular, neither download URLs nor
// credentials from directory listing responses belong in this manifest.
type deferredBatch struct {
	Source                 model.Source          `json:"source"`
	AccountID              string                `json:"accountId"`
	AccountConnectionID    string                `json:"accountConnectionId,omitempty"`
	AllowAutoTransfer      bool                  `json:"allowAutoTransfer,omitempty"` // legacy account preference
	AllowTemporaryTransfer bool                  `json:"allowTemporaryTransfer,omitempty"`
	Files                  []model.File          `json:"files"`
	Remaining              []string              `json:"remaining"`
	Copies                 map[string]model.File `json:"copies,omitempty"`
	State                  string                `json:"state"`
	OriginalBatch          string                `json:"originalBatch,omitempty"`
	CopyAccount            string                `json:"copyAccount,omitempty"`
	CopyGroups             map[string]string     `json:"copyGroups,omitempty"`
	MemberTransfer         bool                  `json:"memberTransfer,omitempty"`
	// A nonnil map scopes this receipt to the members actually submitted by
	// this version. Old receipts may have submitted the whole selection.
	TransferAttempts map[string]string `json:"transferAttempts,omitempty"`
	unpersisted      bool
}

type transferContinuer interface {
	transferTo(context.Context, *APIClient, *Session, model.Source, []model.File, string, *model.TransferReceipt) (*model.TransferReceipt, error)
}

func newDeferredBatch(src model.Source, ss *Session, files []model.File, allowTemporaryTransfer bool) *deferredBatch {
	b := &deferredBatch{
		Source:                 src,
		AccountID:              ss.Capture.AccountID,
		AccountConnectionID:    ss.AccountConnectionID,
		AllowTemporaryTransfer: allowTemporaryTransfer,
		Files:                  publicFiles(files),
		State:                  "planned",
	}
	for _, f := range b.Files {
		b.Remaining = append(b.Remaining, f.ID)
	}
	return b
}

// Called with Service.mu held. The recipe must still name the original batch
// member, even when the actual download comes from an owned copy.
func (s *Service) deferredMember(e *model.ReqExtra) (*deferredBatch, model.File, error) {
	b := s.batches[e.BatchID]
	if b == nil || e.Provider != b.Source.Provider || e.Source != b.Source || e.AccountID != b.AccountID {
		return nil, model.File{}, Fail("invalid_batch", "网盘批次记录缺失或身份不匹配，请保留任务并检查批次记录")
	}
	for _, f := range b.Files {
		if f.ID == e.File.ID && !e.File.IsDir && f.Name == e.File.Name && f.Path == e.File.Path &&
			(f.Size == 0 || f.Size == e.File.Size) && (f.Hash == "" || strings.EqualFold(f.Hash, e.File.Hash)) {
			return b, f, nil
		}
	}
	return nil, model.File{}, Fail("invalid_batch", "任务文件不属于此网盘批次")
}

func (s *Service) deferredLock(id string) chan struct{} {
	s.mu.Lock()
	defer s.mu.Unlock()
	l := s.batchLocks[id]
	if l == nil {
		l = make(chan struct{}, 1)
		s.batchLocks[id] = l
	}
	return l
}

func (s *Service) resolveDeferred(ctx context.Context, ctl *controller.Controller, req *base.Request, e *model.ReqExtra, p Provider) (*Download, error) {
	s.mu.Lock()
	b, original, err := s.deferredMember(e)
	if err != nil {
		s.mu.Unlock()
		return nil, err
	}
	r := s.transfers[e.BatchID]
	state, account, connID := b.State, b.AccountID, b.AccountConnectionID
	if connID == "" {
		connID = e.AccountConnectionID
	}
	explicitCopy := b.CopyAccount != "" || b.MemberTransfer
	copyFile, copied := b.Copies[original.ID]
	pending := r != nil && r.PendingTasks[original.ID] != ""
	needsReconcile := pending || b.unpersisted
	if !copied && r != nil && state == "transfer_failed" && !b.unpersisted {
		// A legacy interrupted receipt can contain independently confirmed
		// members even though its cached batch mapping was never installed.
		copies, _ := batchConfirmedCopies(b, r)
		copyFile, copied = copies[original.ID]
	}
	s.mu.Unlock()

	ss, err := s.recoverySessionForBatch(ctx, e.Provider, e.SessionID, account, e.BatchID, connID)
	if err != nil {
		isCopy := copied || pending || explicitCopy
		if acctSession, acctErr := s.managedAccountSession(ctx, e, connID, isCopy); acctErr == nil && acctSession != nil {
			ss, err = acctSession, nil
		}
	}
	if !explicitCopy && !copied && !pending && err != nil && transfer.RecoveryLeaseFromContext(ctx) == nil {
		// A fresh permission to read the same share is independent of the
		// account into which this batch is allowed to write.
		ss = s.sourceSession(e)
		if ss != nil {
			err = nil
		}
	}
	if err != nil {
		return nil, err
	}
	defer s.rememberSessionCache(ss, e.Source)
	client := s.newAPIClientForSession(ctl, req, p.Info(), ss)
	if needsReconcile && !copied {
		updated, reconcileErr := s.reconcileDeferred(ctx, ctl, req, e.BatchID, ss)
		if updated != nil {
			s.mu.Lock()
			copyFile, copied = s.batches[e.BatchID].Copies[original.ID]
			s.mu.Unlock()
		}
		if !copied && reconcileErr != nil {
			return nil, reconcileErr
		}
	}
	if copied {
		if ss.Capture.AccountID != account {
			return nil, LoginRequired(e.Provider)
		}
		return resolveDeferredCopy(ctx, client, ss, p, e.Source, original, copyFile)
	}
	if !explicitCopy {
		d, resolveErr := resolveDownload(ctx, p, client, ss, e.Source, original)
		var typed *Error
		// Baidu -20 is verification_required and follows the original share
		// verification route even when this download allows necessary copies.
		if !errors.As(resolveErr, &typed) || typed.Code != "transfer_required" {
			return d, resolveErr
		}
	}
	copyFile, err = s.transferDeferred(ctx, client, ss, e, p)
	if err != nil {
		return nil, err
	}
	return resolveDeferredCopy(ctx, client, ss, p, e.Source, original, copyFile)
}

// transferDeferred serializes mutations by receipt. Without a continuation
// API, a provider receives a private receipt for this member so its Transfer
// cannot recreate the folder owned by an earlier member.
func (s *Service) transferDeferred(ctx context.Context, client *APIClient, ss *Session, e *model.ReqExtra, p Provider) (model.File, error) {
	l := s.deferredLock(e.BatchID)
	select {
	case l <- struct{}{}:
		defer func() { <-l }()
	case <-ctx.Done():
		return model.File{}, ctx.Err()
	}
	if err := checkRecoveryContext(ctx); err != nil {
		return model.File{}, err
	}
	s.mu.Lock()
	b, original, err := s.deferredMember(e)
	if err != nil {
		s.mu.Unlock()
		return model.File{}, err
	}
	if copyFile, copied := b.Copies[original.ID]; copied {
		s.mu.Unlock()
		if ss.Capture.AccountID != b.AccountID {
			return model.File{}, LoginRequired(e.Provider)
		}
		return copyFile, nil
	}
	if !slices.Contains(b.Remaining, original.ID) {
		s.mu.Unlock()
		return model.File{}, Fail("invalid_transfer", "此文件已经完成下载")
	}
	prior := clone(s.transfers[e.BatchID])
	retryRejected := b.CopyAccount != "" && b.TransferAttempts[original.ID] == "retry"
	if prior != nil && (b.TransferAttempts == nil || prior.FolderID == "" ||
		(b.TransferAttempts[original.ID] != "" && !retryRejected) ||
		prior.State == "cleaning" || prior.State == "cleaned" || prior.State == "cleanup_failed") {
		s.mu.Unlock()
		return model.File{}, Fail("transfer_failed", deferredFailureMessage)
	}
	if b.CopyAccount == "" {
		if !b.AllowTemporaryTransfer {
			s.mu.Unlock()
			return model.File{}, Fail("transfer_consent_required", "此分享需要临时转存。请在确认下载时勾选本次转存许可，重新同步登录不会授予许可")
		}
		if !s.canAutoTransferLocked(ss, b.AccountConnectionID, b.AccountID) {
			s.mu.Unlock()
			if e.Provider == "quark" && ss.Capture.AccountID == b.AccountID {
				return model.File{}, Fail("transfer_identity_required", "夸克临时转存需要可跨重启确认的原网盘账号，请先连接并验证账号")
			}
			return model.File{}, LoginRequired(e.Provider)
		}
	} else if ss.Capture.AccountID != b.AccountID {
		s.mu.Unlock()
		return model.File{}, LoginRequired(e.Provider)
	}
	// A long API cooldown is handed back to the queue before the first side
	// effect of this member. Its in-flight queries then wait in place.
	if client.budget != nil {
		if until := client.budget.APICooldown(client.source); !until.IsZero() && transfer.ShouldDefer(ctx, time.Until(until)) {
			s.mu.Unlock()
			return model.File{}, &Error{Code: "rate_limited", Message: "网盘接口请求过于频繁，请稍后重试",
				cause: &transfer.DeferredError{Until: until}}
		}
	}
	continuer, canContinue := p.(transferContinuer)
	if id := b.CopyGroups[original.ID]; id != "" && (s.batches[id] == nil || !s.batches[id].MemberTransfer) {
		s.mu.Unlock()
		return model.File{}, Fail("transfer_required", "请继续已授权转存的原任务")
	}
	if !canContinue && b.OriginalBatch == "" && prior == nil && len(b.Files) > 1 {
		next, err := s.memberTransferLocked(e, b, original)
		s.mu.Unlock()
		if err != nil {
			return model.File{}, err
		}
		return s.transferDeferred(ctx, client, ss, next, p)
	}
	if prior != nil && !canContinue {
		s.mu.Unlock()
		return model.File{}, Fail("transfer_failed", deferredFailureMessage)
	}

	oldBatch := clone(b)
	if b.TransferAttempts == nil {
		b.TransferAttempts = map[string]string{}
	}
	b.TransferAttempts[original.ID] = "submitted"
	b.State = "transferring"
	cur := clone(prior)
	if cur == nil {
		cur = &model.TransferReceipt{
			Version: 2, BatchID: e.BatchID, Provider: e.Provider, AccountID: b.AccountID,
			AccountConnectionID: b.AccountConnectionID, Source: b.Source,
		}
	}
	cur.State, cur.Message = "transferring", deferredFailureMessage
	cur.Remaining = clone(b.Remaining)
	s.transfers[e.BatchID] = cur
	if err := s.persistLocked(); err != nil {
		s.batches[e.BatchID] = oldBatch
		if prior == nil {
			delete(s.transfers, e.BatchID)
		} else {
			s.transfers[e.BatchID] = prior
		}
		s.mu.Unlock()
		return model.File{}, err
	}
	s.mu.Unlock()

	progressCtx := withTransferProgress(transfer.WithoutDeferral(ctx), func(ev TransferProgressEvent) error {
		s.mu.Lock()
		defer s.mu.Unlock()
		cur := s.transfers[e.BatchID]
		if ev.FolderID != "" {
			cur.FolderID = ev.FolderID
		}
		if ev.PendingFile == original.ID && ev.PendingTask != "" {
			if cur.PendingTasks == nil {
				cur.PendingTasks = map[string]string{}
			}
			cur.PendingTasks[original.ID] = ev.PendingTask
		}
		if ev.Receipt != nil {
			cur.CreatedIDs = clone(ev.Receipt.CreatedIDs)
			cur.Files = publicFiles(ev.Receipt.Files)
		}
		if ev.ClearPending == original.ID {
			if copies, _ := deferredPartialCopies(b.Files, cur); copies[original.ID].ID != "" {
				delete(cur.PendingTasks, ev.ClearPending)
				b.TransferAttempts[original.ID] = "confirmed"
			}
		}
		return s.persistLocked()
	})
	files := []model.File{original}
	var result *model.TransferReceipt
	var transferErr error
	if prior != nil {
		result, transferErr = continuer.transferTo(progressCtx, client, ss, e.Source, files, e.BatchID, prior)
	} else {
		result, transferErr = p.Transfer(progressCtx, client, ss, e.Source, files, e.BatchID)
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	b = s.batches[e.BatchID]
	cur = s.transfers[e.BatchID]
	if result != nil {
		if cur.FolderID == "" {
			cur.FolderID = result.FolderID
		}
		cur.CreatedIDs = clone(result.CreatedIDs)
		cur.Files = publicFiles(result.Files)
	}
	var rejected *rejectedTransfer
	if errors.As(transferErr, &rejected) {
		b.TransferAttempts[original.ID] = "rejected"
	} else if transferErr == nil && cur.PendingTasks[original.ID] == "" {
		if copies, _ := deferredPartialCopies(b.Files, cur); copies[original.ID].ID != "" {
			b.TransferAttempts[original.ID] = "confirmed"
		}
	}
	if err := s.commitDeferredReceiptLocked(b, cur); err != nil {
		return model.File{}, err
	}
	if copyFile, ok := b.Copies[original.ID]; ok {
		return copyFile, nil
	}
	if transferErr != nil {
		return model.File{}, transferErr
	}
	return model.File{}, Fail("invalid_transfer", deferredFailureMessage)
}

// Only an explicit remote rejection with no task ID or copy mapping can make
// an already attempted member eligible for deliberate recovery.
type rejectedTransfer struct{ error }

func (e *rejectedTransfer) Unwrap() error { return e.error }

func (s *Service) memberTransferLocked(e *model.ReqExtra, b *deferredBatch, original model.File) (*model.ReqExtra, error) {
	id := b.CopyGroups[original.ID]
	if id == "" {
		id = randomID()
		if b.CopyGroups == nil {
			b.CopyGroups = map[string]string{}
		}
		b.CopyGroups[original.ID] = id
		s.batches[id] = &deferredBatch{
			Source: b.Source, AccountID: b.AccountID, AccountConnectionID: b.AccountConnectionID,
			AllowTemporaryTransfer: b.AllowTemporaryTransfer, OriginalBatch: e.BatchID, MemberTransfer: true,
			Files: []model.File{original}, Remaining: []string{original.ID}, State: "planned",
		}
		if err := s.persistLocked(); err != nil {
			delete(b.CopyGroups, original.ID)
			delete(s.batches, id)
			return nil, err
		}
	}
	group := s.batches[id]
	if group == nil || !group.MemberTransfer || group.OriginalBatch != e.BatchID {
		return nil, Fail("invalid_batch", "临时转存记录与原任务不匹配")
	}
	next := *e
	next.BatchID = id
	return &next, nil
}

// ReconcileTransfer queries only recorded task IDs. Each valid mapping can be
// consumed immediately even if another member remains unconfirmed.
func (s *Service) ReconcileTransfer(ctx context.Context, ctl *controller.Controller, req *base.Request, batchID string) (*model.TransferReceipt, error) {
	return s.reconcileDeferred(ctx, ctl, req, batchID, nil)
}

func (s *Service) reconcileDeferred(ctx context.Context, ctl *controller.Controller, req *base.Request, batchID string, ss *Session) (*model.TransferReceipt, error) {
	l := s.deferredLock(batchID)
	select {
	case l <- struct{}{}:
		defer func() { <-l }()
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	if err := checkRecoveryContext(ctx); err != nil {
		return nil, err
	}
	s.mu.Lock()
	r := clone(s.transfers[batchID])
	s.mu.Unlock()
	if r == nil {
		return nil, Fail("not_found", "转存记录不存在")
	}
	if r.State != "transfer_failed" && r.State != "transferring" {
		return r, nil
	}
	updated := r
	var err error
	if len(r.PendingTasks) > 0 {
		p := s.providers[r.Provider]
		reconciler, ok := p.(TransferReconciler)
		if !ok {
			return r, Fail("unsupported", "此网盘暂不支持转存结果自动核对")
		}
		if ss == nil {
			ss, err = s.recoverySessionForBatch(ctx, r.Provider, "", r.AccountID, batchID, r.AccountConnectionID)
			if err != nil {
				dummy := &model.ReqExtra{Provider: r.Provider, Source: r.Source, AccountID: r.AccountID, AccountConnectionID: r.AccountConnectionID, BatchID: batchID}
				if managed, acctErr := s.managedAccountSession(ctx, dummy, r.AccountConnectionID, true); acctErr == nil && managed != nil {
					ss, err = managed, nil
				}
			}
		}
		if err != nil {
			return r, err
		}
		if ss.Capture.AccountID != r.AccountID {
			return r, LoginRequired(r.Provider)
		}
		updated, err = reconciler.ReconcileTransfer(ctx, s.newAPIClientForSession(ctl, req, p.Info(), ss), ss, r)
		if updated == nil {
			return r, err
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	current := s.transfers[batchID]
	if b := s.batches[batchID]; b != nil {
		// Task queries may identify a new remote ID without repeating original
		// metadata. Restore that metadata from the frozen selection only.
		byID := make(map[string]model.File, len(b.Files))
		for _, f := range b.Files {
			byID[f.ID] = f
		}
		for i := range updated.Files {
			f := &updated.Files[i]
			id := f.Meta["source_id"]
			if original, ok := byID[id]; ok && current.PendingTasks[id] != "" && updated.PendingTasks[id] == "" &&
				f.Name == id && f.Path == "" && f.Size == 0 && f.Hash == "" {
				f.Name, f.Path, f.Size, f.Hash = original.Name, original.Path, original.Size, original.Hash
			}
		}
		updated.Files = publicFiles(updated.Files)
		updated.Remaining = clone(b.Remaining)
		updated.AccountingError = current.AccountingError
		oldAttempts := clone(b.TransferAttempts)
		if b.TransferAttempts != nil {
			confirmed, _ := confirmedDeferredCopies(b.Files, updated)
			for id := range current.PendingTasks {
				if confirmed[id].ID != "" && b.TransferAttempts[id] == "submitted" {
					b.TransferAttempts[id] = "confirmed"
				}
			}
		}
		s.transfers[batchID] = updated
		if saveErr := s.commitDeferredReceiptLocked(b, updated); saveErr != nil {
			b.TransferAttempts = oldAttempts
			s.transfers[batchID] = current
			return clone(current), saveErr
		}
	} else {
		s.transfers[batchID] = updated
		if saveErr := s.persistLocked(); saveErr != nil {
			s.transfers[batchID] = current
			return clone(current), saveErr
		}
	}
	return clone(updated), err
}

func (s *Service) commitDeferredReceiptLocked(b *deferredBatch, r *model.TransferReceipt) error {
	copies, valid := batchConfirmedCopies(b, r)
	expected := len(b.TransferAttempts)
	if expected == 0 {
		expected = len(b.Files)
	}
	r.Remaining = clone(b.Remaining)
	oldCopies := b.Copies
	b.Copies = copies
	b.State, r.State, r.Message = "transfer_failed", "transfer_failed", deferredFailureMessage
	if valid && expected == len(copies) && len(r.PendingTasks) == 0 {
		b.State, r.State, r.Message = "downloading", "downloading", ""
	}
	if err := s.persistLocked(); err != nil {
		b.Copies = oldCopies
		b.unpersisted = true
		b.State, r.State, r.Message = "transfer_failed", "transfer_failed", deferredFailureMessage
		return err
	}
	b.unpersisted = false
	return nil
}

func batchConfirmedCopies(b *deferredBatch, r *model.TransferReceipt) (map[string]model.File, bool) {
	copies, valid := confirmedDeferredCopies(b.Files, r)
	if b.TransferAttempts != nil {
		for id := range copies {
			if b.TransferAttempts[id] != "confirmed" {
				delete(copies, id)
				valid = false
			}
		}
	}
	return copies, valid
}

func deferredCopies(files []model.File, r *model.TransferReceipt) (map[string]model.File, error) {
	copies, valid := confirmedDeferredCopies(files, r)
	if !valid || len(copies) != len(files) {
		return nil, Fail("invalid_transfer", deferredFailureMessage)
	}
	return copies, nil
}

func confirmedDeferredCopies(files []model.File, r *model.TransferReceipt) (map[string]model.File, bool) {
	copies, valid := deferredPartialCopies(files, r)
	if r != nil {
		for id := range r.PendingTasks {
			delete(copies, id)
		}
	}
	return copies, valid
}

// Each eligible mapping must be unique in both directions and prove that the
// copy belongs in the owned folder. Unrelated malformed or missing mappings
// can prevent cleanup without blocking independently confirmed members.
func deferredPartialCopies(files []model.File, r *model.TransferReceipt) (map[string]model.File, bool) {
	copies := map[string]model.File{}
	if r == nil || r.FolderID == "" {
		return copies, false
	}
	originals := make(map[string]model.File, len(files))
	for _, f := range files {
		originals[f.ID] = f
	}
	created := map[string]int{}
	bySource, byCopy := map[string]int{}, map[string]int{}
	for _, id := range r.CreatedIDs {
		created[id]++
	}
	for _, f := range r.Files {
		bySource[f.Meta["source_id"]]++
		byCopy[f.ID]++
	}
	for _, f := range r.Files {
		id := f.Meta["source_id"]
		original, ok := originals[id]
		_, isOriginal := originals[f.ID]
		if !ok || isOriginal || f.ID == r.FolderID || created[f.ID] != 1 || byCopy[f.ID] != 1 || bySource[id] != 1 ||
			f.IsDir || f.Meta["parent_id"] != r.FolderID || validateFile(f) != nil || f.Name != original.Name ||
			f.Path != original.Path || (original.Size > 0 && f.Size != original.Size) ||
			(original.Hash != "" && !strings.EqualFold(f.Hash, original.Hash)) {
			continue
		}
		copies[id] = f
	}
	return copies, len(copies) == len(r.Files) && len(copies) == len(r.CreatedIDs)
}

func resolveDeferredCopy(ctx context.Context, client *APIClient, ss *Session, p Provider, src model.Source, original, copyFile model.File) (*Download, error) {
	src.ShareID, src.ParentID = "", copyFile.Meta["parent_id"]
	d, err := resolveDownload(ctx, p, client, ss, src, copyFile)
	if err != nil {
		return nil, err
	}
	if d == nil || d.File.ID != copyFile.ID || (d.File.Size > 0 && original.Size > 0 && d.File.Size != original.Size) ||
		(d.File.Hash != "" && original.Hash != "" && !strings.EqualFold(d.File.Hash, original.Hash)) {
		return nil, Fail("invalid_file", "网盘返回的转存副本身份或内容不匹配")
	}
	// Validate the provider's copy identity before restoring the public recipe
	// identity expected by the fetcher. Keep the returned size/hash for its checks.
	d = clone(d)
	d.File.ID, d.File.Name, d.File.Path = original.ID, original.Name, original.Path
	return d, nil
}

// A continuation can write into the verified folder. Cleanup separately
// confirms that each remote child belongs to the receipt before deleting it.
func ownedTransferFolder(ctx context.Context, p Provider, c *APIClient, ss *Session, r *model.TransferReceipt, root string) error {
	bad := Fail("ownership_error", "无法确认临时目录属于当前账号和批次")
	if r == nil || ss == nil || r.Provider != p.Info().ID || r.AccountID == "" || r.AccountID != ss.Capture.AccountID || r.FolderID == "" || r.BatchID == "" {
		return bad
	}
	src := r.Source
	src.ShareID, src.ParentID = "", root
	cursor := ""
	seen := map[string]bool{}
	for !seen[cursor] {
		seen[cursor] = true
		listing, err := p.List(ctx, c, ss, src, cursor)
		if err != nil {
			return err
		}
		if listing == nil {
			return bad
		}
		for _, f := range listing.Files {
			if f.ID == r.FolderID {
				if !f.IsDir || f.Name != folderName(r.BatchID) ||
					(root == "/" && f.Meta["remote_path"] != path.Join(root, f.Name)) {
					return bad
				}
				return nil
			}
		}
		cursor = listing.NextPage
		if cursor == "" {
			break
		}
	}
	return bad
}

func (s *Service) recordDeferredMember(e *model.ReqExtra) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	b, _, err := s.deferredMember(e)
	if err != nil {
		return false, err
	}
	r := s.transfers[e.BatchID]
	if index := slices.Index(b.Remaining, e.File.ID); index >= 0 {
		oldRemaining := b.Remaining
		b.Remaining = slices.Delete(clone(oldRemaining), index, index+1)
		var receiptRemaining []string
		if r != nil {
			receiptRemaining = r.Remaining
			r.Remaining = clone(b.Remaining)
		}
		if err := s.persistLocked(); err != nil {
			b.Remaining = oldRemaining
			if r != nil {
				r.Remaining = receiptRemaining
			}
			return false, err
		}
	}
	return len(b.Remaining) == 0 && b.State == "downloading" && r != nil && len(r.PendingTasks) == 0 &&
		(r.State == "downloading" || r.State == "cleanup_failed"), nil
}

func (s *Service) completeDeferred(ctx context.Context, ctl *controller.Controller, req *base.Request, e *model.ReqExtra) error {
	ready, err := s.recordDeferredMember(e)
	if err != nil {
		return err
	}
	if ready {
		if cleanErr := s.Cleanup(ctx, ctl, req, e.BatchID); cleanErr != nil {
			return &CleanupError{Err: cleanErr}
		}
	}
	return nil
}
