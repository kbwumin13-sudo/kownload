package netdisk

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/internal/controller"
	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

type deferredStore struct {
	data   []byte
	saves  int
	failAt int
}

func (s *deferredStore) Load(v any) (bool, error) {
	if len(s.data) == 0 {
		return false, nil
	}
	return true, json.Unmarshal(s.data, v)
}
func (s *deferredStore) Save(v any) error {
	s.saves++
	if s.saves == s.failAt {
		return errors.New("state unavailable")
	}
	s.data, _ = json.Marshal(v)
	return nil
}
func (s *deferredStore) Delete() error { s.data = nil; return nil }

type deferredProvider struct {
	testProvider
	mu            sync.Mutex
	transfers     int
	cleanups      int
	resolveCalls  []string
	transferFiles []model.File
	require       string
	partial       bool
	ambiguous     bool
	badMapping    bool
	badDownload   bool
	cleanupErr    error
	started       chan struct{}
	release       chan struct{}
	startOnce     sync.Once
	reconciled    map[string]string
}

func (*deferredProvider) List(context.Context, *APIClient, *Session, model.Source, string) (*model.Listing, error) {
	return &model.Listing{Files: []model.File{
		{ID: "A", Name: "a.bin", Size: 3, Hash: "abc", Meta: map[string]string{"parent_id": "folder", "share_fid_token": "private-directory-token"}},
		{ID: "B", Name: "b.bin", Size: 4, Meta: map[string]string{"parent_id": "folder"}},
		{ID: "C", Name: "c.bin", Size: 5, Meta: map[string]string{"parent_id": "folder"}},
	}}, nil
}
func (p *deferredProvider) Resolve(_ context.Context, _ *APIClient, _ *Session, src model.Source, f model.File) (*Download, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.resolveCalls = append(p.resolveCalls, f.ID)
	if src.ShareID != "" && (p.require == "all" || p.require == f.ID) {
		return nil, TransferRequired()
	}
	if src.ShareID == "" && p.badDownload {
		f.ID = "wrong-copy"
	}
	return &Download{URL: "https://cdn.quark.cn/" + f.ID + "?token=private-download-token", File: f, Header: map[string]string{"Authorization": "private-header"}}, nil
}
func (p *deferredProvider) VerifyAccount(context.Context, *APIClient, *Session) (*VerifiedAccount, error) {
	return &VerifiedAccount{AccountID: "account-one", IdentityVerified: true, SupportsPersist: true}, nil
}

func (p *deferredProvider) Transfer(ctx context.Context, c *APIClient, ss *Session, src model.Source, fs []model.File, id string) (*model.TransferReceipt, error) {
	return p.transferTo(ctx, c, ss, src, fs, id, nil)
}

func (p *deferredProvider) transferTo(ctx context.Context, _ *APIClient, _ *Session, _ model.Source, fs []model.File, _ string, prior *model.TransferReceipt) (*model.TransferReceipt, error) {
	p.mu.Lock()
	p.transfers++
	p.transferFiles = append(p.transferFiles, clone(fs)...)
	p.mu.Unlock()
	if p.started != nil {
		p.startOnce.Do(func() { close(p.started) })
	}
	if p.release != nil {
		select {
		case <-p.release:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	if p.ambiguous {
		return nil, errors.New("uncertain remote result")
	}
	r := clone(prior)
	if r == nil {
		r = &model.TransferReceipt{FolderID: "temporary-folder"}
	}
	for _, f := range fs {
		if p.partial {
			if err := emitTransferProgress(ctx, TransferProgressEvent{FolderID: r.FolderID, PendingFile: f.ID, PendingTask: "task-" + f.ID, Receipt: r}); err != nil {
				return r, err
			}
			return r, errors.New("transfer stopped")
		}
		copyFile := mappedFile(f, "copy-"+f.ID, r.FolderID)
		if p.badMapping {
			copyFile.Meta["source_id"] = "unselected"
		}
		r.Files = append(r.Files, copyFile)
		r.CreatedIDs = append(r.CreatedIDs, copyFile.ID)
	}
	return r, nil
}

func (p *deferredProvider) ReconcileTransfer(_ context.Context, _ *APIClient, _ *Session, r *model.TransferReceipt) (*model.TransferReceipt, error) {
	r = clone(r)
	for id := range r.PendingTasks {
		if copyID := p.reconciled[id]; copyID != "" {
			if err := recordCreated(r, model.File{ID: id, Name: id}, copyID); err != nil {
				return r, err
			}
			delete(r.PendingTasks, id)
		}
	}
	return r, nil
}

func (p *deferredProvider) Cleanup(_ context.Context, _ *APIClient, _ *Session, r *model.TransferReceipt) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if len(r.Remaining) > 0 {
		return errors.New("cleaned active batch")
	}
	if p.cleanupErr != nil {
		return p.cleanupErr
	}
	p.cleanups++
	return nil
}

func deferredPrepare(t *testing.T, p *deferredProvider, store *deferredStore) (*Service, *Prepared) {
	t.Helper()
	s := NewService(p)
	if store != nil {
		s.SetStateStore(store)
	}
	cap := rememberedDeferredCapture(t, s)
	out, err := s.PrepareWithOptions(context.Background(), controller.NewController(), &base.Request{URL: cap.Source.URL}, cap.Source, cap.SessionID,
		[]model.File{{ID: "folder", Name: "Folder", IsDir: true}}, nil, PrepareOptions{AllowTemporaryTransfer: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(p.resolveCalls) != 0 || p.transfers != 0 || len(out.Reqs) != 3 {
		t.Fatal("Prepare did network link/transfer work or lost files")
	}
	return s, out
}

func rememberedDeferredCapture(t *testing.T, s *Service) *CaptureResult {
	t.Helper()
	s.SetSecretStore(NewMemorySecretStore())
	src, err := s.Detect("https://pan.quark.cn/s/share")
	if err != nil {
		t.Fatal(err)
	}
	req, err := s.RequestBrowserWithOptions(src, BrowserRequestOptions{RememberAccount: true})
	if err != nil {
		t.Fatal(err)
	}
	claim, err := s.Claim(src.URL, "browser-one", "chrome", "tab-one", req.ID)
	if err != nil || claim == nil {
		t.Fatal(claim, err)
	}
	res, err := s.CaptureContext(context.Background(), nil, req.ID, claim.Nonce, model.Capture{
		Provider: "quark", SourcePage: src.URL, Browser: "chrome", InstanceID: "browser-one", ContextID: "tab-one",
		Cookies: []model.Cookie{{Name: "__puus", Value: "private-cookie", Domain: ".quark.cn", Path: "/", Secure: true}},
	})
	if err != nil || res.AccountConnection == nil || !res.AccountConnection.IdentityVerified {
		t.Fatal(res, err)
	}
	return res
}

func reopenDeferred(s *Service, p *deferredProvider, store *deferredStore) *Service {
	reopened := NewService(p)
	reopened.SetStateStore(store)
	reopened.SetSecretStore(s.secretStore())
	return reopened
}

func deferredResolve(s *Service, out *Prepared, i int) (*Download, error) {
	item := out.Reqs[i]
	return s.Resolve(context.Background(), controller.NewController(), item.Req, item.Req.Extra.(*model.ReqExtra))
}
func deferredComplete(s *Service, out *Prepared, i int) {
	item := out.Reqs[i]
	s.Complete(context.Background(), controller.NewController(), item.Req, item.Req.Extra.(*model.ReqExtra))
}

func TestDeferredLaterTransferCopiesOnlyTheNeededMemberAfterRestart(t *testing.T) {
	p := &deferredProvider{require: "C"}
	store := &deferredStore{}
	s, out := deferredPrepare(t, p, store)
	for i := 0; i < 2; i++ {
		d, err := deferredResolve(s, out, i)
		if err != nil || d.File.ID != []string{"A", "B"}[i] {
			t.Fatal(d, err)
		}
		deferredComplete(s, out, i)
	}
	if _, err := deferredResolve(s, out, 2); err != nil {
		t.Fatal(err)
	}
	if p.transfers != 1 || len(p.transferFiles) != 1 || p.transferFiles[0].ID != "C" || p.cleanups != 0 {
		t.Fatal("late transfer lost batch or cleaned early")
	}
	if r := s.Transfers()[0]; len(r.Remaining) != 1 || r.Remaining[0] != "C" {
		t.Fatal("lost completed originals", r)
	}
	for _, content := range [][]byte{store.data, mustDeferredJSON(t, out)} {
		if strings.Contains(string(content), "private-") || strings.Contains(string(content), "cdn.quark.cn") || strings.Contains(string(content), "share_fid_token") {
			t.Fatal("persisted credentials or link")
		}
	}
	s = reopenDeferred(s, p, store)
	d, err := deferredResolve(s, out, 2)
	if err != nil || d.File.ID != "C" || d.File.Path != "Folder" || !strings.Contains(d.URL, "copy-C") {
		t.Fatal(d, err)
	}
	if p.transfers != 1 {
		t.Fatal("restart recreated copies")
	}
	deferredComplete(s, out, 2)
	deferredComplete(s, out, 2)
	if p.cleanups != 1 || s.Transfers()[0].State != "cleaned" {
		t.Fatal("batch did not clean exactly once")
	}
}

func mustDeferredJSON(t *testing.T, v any) []byte {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestDeferredConcurrentResolveTransfersEachMemberOnceAndWaitsForAllSuccess(t *testing.T) {
	p := &deferredProvider{require: "all", started: make(chan struct{}), release: make(chan struct{})}
	s, out := deferredPrepare(t, p, &deferredStore{})
	var wg sync.WaitGroup
	results := make(chan error, len(out.Reqs))
	for i := range out.Reqs {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			d, err := deferredResolve(s, out, i)
			if err == nil && d.File.ID != []string{"A", "B", "C"}[i] {
				err = fmt.Errorf("wrong recipe identity: %s", d.File.ID)
			}
			results <- err
		}(i)
	}
	<-p.started
	if err := s.Cleanup(context.Background(), controller.NewController(), out.Reqs[0].Req, out.BatchID); err == nil {
		t.Fatal("cleaned in-flight transfer")
	}
	close(p.release)
	wg.Wait()
	for range out.Reqs {
		if err := <-results; err != nil {
			t.Fatal(err)
		}
	}
	var submitted []string
	for _, file := range p.transferFiles {
		submitted = append(submitted, file.ID)
	}
	slices.Sort(submitted)
	if !slices.Equal(submitted, []string{"A", "B", "C"}) || p.transfers != 3 {
		t.Fatal("each member should be copied once", submitted, p.transfers)
	}
	deferredComplete(s, out, 0)
	deferredComplete(s, out, 1)
	if p.cleanups != 0 {
		t.Fatal("partial success cleaned")
	}
	deferredComplete(s, out, 2)
	if p.cleanups != 1 {
		t.Fatal("all successes did not clean")
	}
}

func TestDeferredFailedOrUncertainTransferNeverRecreatesCopies(t *testing.T) {
	for _, mode := range []string{"partial", "ambiguous", "mapping", "save-before", "save-after"} {
		t.Run(mode, func(t *testing.T) {
			p := &deferredProvider{require: "all", partial: mode == "partial", ambiguous: mode == "ambiguous", badMapping: mode == "mapping"}
			store := &deferredStore{}
			s, out := deferredPrepare(t, p, store)
			if mode == "save-before" {
				store.failAt = store.saves + 1
			}
			if mode == "save-after" {
				store.failAt = store.saves + 2
			}
			if _, err := deferredResolve(s, out, 0); err == nil {
				t.Fatal("failed transfer accepted")
			}
			calls := p.transfers
			if mode == "save-before" && calls != 0 {
				t.Fatal("copied before intent save succeeded")
			}
			if mode == "save-before" {
				if len(s.Transfers()) != 0 {
					t.Fatal("failed intent save left an attempted receipt")
				}
				return
			}
			if _, err := deferredResolve(s, out, 0); mode != "save-after" && (err == nil || p.transfers != calls) {
				t.Fatal("retried uncertain transfer", err)
			}
			r := s.Transfers()[0]
			if mode != "save-after" && (r.State != "transfer_failed" || (mode == "partial" && r.PendingTasks["A"] != "task-A")) {
				t.Fatal("lost failed receipt", r)
			}
			s = reopenDeferred(s, p, store)
			if _, err := deferredResolve(s, out, 0); mode != "save-after" && (err == nil || p.transfers != calls) {
				t.Fatal("restart repeated an uncertain transfer", err)
			}
			for i := range out.Reqs {
				deferredComplete(s, out, i)
			}
			if mode != "save-after" {
				if err := s.Cleanup(context.Background(), controller.NewController(), out.Reqs[0].Req, out.BatchID); err == nil || p.cleanups != 0 {
					t.Fatal("failed transfer enabled cleanup")
				}
			}
		})
	}
}

func TestDeferredWrongAccountMissingManifestAndChangedRecipeFailClosed(t *testing.T) {
	p := &deferredProvider{require: "all"}
	store := &deferredStore{}
	s, out := deferredPrepare(t, p, store)
	if _, err := deferredResolve(s, out, 0); err != nil {
		t.Fatal(err)
	}
	s = NewService(p)
	s.SetStateStore(store)
	_, err := s.Capture("", "", model.Capture{Provider: "quark", SourcePage: "https://pan.quark.cn/s/share", InstanceID: "other", ContextID: "tab", AccountID: "other-account"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := deferredResolve(s, out, 1); err == nil {
		t.Fatal("copy read under wrong account")
	}
	testCapture(t, s)
	changed := clone(out.Reqs[1].Req.Extra.(*model.ReqExtra))
	changed.File.ID = "unselected"
	if _, err := s.Resolve(context.Background(), controller.NewController(), out.Reqs[1].Req, changed); err == nil {
		t.Fatal("accepted foreign file")
	}
	s.Complete(context.Background(), controller.NewController(), out.Reqs[1].Req, changed)
	if len(s.Transfers()[0].Remaining) != 3 {
		t.Fatal("foreign completion modified batch")
	}
	s = NewService(p)
	testCapture(t, s)
	if _, err := deferredResolve(s, out, 1); err == nil || p.transfers != 1 {
		t.Fatal("missing manifest bypassed identity")
	}
}

func TestDeferredCopyDownloadIdentityValidatedBeforeRemapping(t *testing.T) {
	p := &deferredProvider{require: "all", badDownload: true}
	s, out := deferredPrepare(t, p, &deferredStore{})
	if _, err := deferredResolve(s, out, 0); err == nil {
		t.Fatal("wrong provider copy identity was remapped")
	}
	if p.cleanups != 0 || len(s.Transfers()[0].Remaining) != 3 {
		t.Fatal("failed download enabled cleanup")
	}
}

func TestDeferredOriginalReauthorizationDoesNotAuthorizeCopies(t *testing.T) {
	p := &deferredProvider{}
	store := &deferredStore{}
	s := NewService(p)
	s.SetStateStore(store)
	captured := testCapture(t, s)
	out, err := s.PrepareWithOptions(context.Background(), nil, &base.Request{URL: captured.Source.URL}, captured.Source, captured.SessionID,
		[]model.File{{ID: "folder", Name: "Folder", IsDir: true}}, nil, PrepareOptions{AllowTemporaryTransfer: true})
	if err != nil {
		t.Fatal(err)
	}
	s = NewService(p)
	s.SetStateStore(store)
	_, err = s.Capture("", "", model.Capture{Provider: "quark", SourcePage: "https://pan.quark.cn/s/share", InstanceID: "new-browser", ContextID: "new-tab", AccountID: "rotated-cookie-identity"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err = deferredResolve(s, out, 0); err != nil {
		t.Fatalf("reauthorized shared original failed: %v", err)
	}
	p.require = "B"
	if _, err = deferredResolve(s, out, 1); err == nil {
		t.Fatal("reauthorization permitted copying into another account")
	}
	if p.transfers != 0 {
		t.Fatal("wrong account created copies")
	}
}

func TestDeferredTransferMayFillUnknownSize(t *testing.T) {
	f := model.File{ID: "A", Name: "a", Path: "Folder"}
	copyFile := mappedFile(f, "copy-A", "temporary-folder")
	copyFile.Size = 5
	r := &model.TransferReceipt{FolderID: "temporary-folder", CreatedIDs: []string{"copy-A"}, Files: []model.File{copyFile}}
	if _, err := deferredCopies([]model.File{f}, r); err != nil {
		t.Fatalf("unknown size could not be filled: %v", err)
	}
	f.Size = 3
	if _, err := deferredCopies([]model.File{f}, r); err == nil {
		t.Fatal("known size mismatch was accepted")
	}
}

func TestDeferredPersonalPrepareResolvesNoLinks(t *testing.T) {
	p := &deferredProvider{}
	s := NewService(p)
	cap, err := s.Capture("", "", model.Capture{Provider: "quark", SourcePage: "https://pan.quark.cn/list", InstanceID: "browser", ContextID: "tab", AccountID: "account-one"})
	if err != nil {
		t.Fatal(err)
	}
	for _, selected := range [][]model.File{
		{{ID: "folder", Name: "Folder", IsDir: true}},
		{{ID: "A", Name: "a.bin", Size: 1 << 40}},
	} {
		out, err := s.Prepare(context.Background(), controller.NewController(), &base.Request{URL: cap.Source.URL}, cap.Source, cap.SessionID, selected, nil)
		if err != nil || len(out.Reqs) == 0 || len(p.resolveCalls) != 0 {
			t.Fatal("personal Prepare resolved links", err)
		}
	}
}

func TestDeferredInterruptedTransferAndCanceledWaitDoNotCopyAgain(t *testing.T) {
	p := &deferredProvider{require: "all", started: make(chan struct{}), release: make(chan struct{})}
	store := &deferredStore{}
	s, out := deferredPrepare(t, p, store)
	done := make(chan error, 1)
	go func() { _, err := deferredResolve(s, out, 0); done <- err }()
	<-p.started
	// Model a process restart from the durable intent while the provider has
	// not returned a receipt. That state must not authorize a second transfer.
	restarted := reopenDeferred(s, p, &deferredStore{data: append([]byte(nil), store.data...)})
	if _, err := deferredResolve(restarted, out, 0); err == nil {
		t.Fatal("interrupted transfer recreated copies")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Millisecond)
	defer cancel()
	item := out.Reqs[1]
	wait := make(chan error, 1)
	go func() {
		_, err := s.Resolve(ctx, controller.NewController(), item.Req, item.Req.Extra.(*model.ReqExtra))
		wait <- err
	}()
	select {
	case err := <-wait:
		if !errors.Is(err, context.DeadlineExceeded) {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		close(p.release)
		<-done
		t.Fatal("canceled slot waited for the whole transfer")
	}
	close(p.release)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if p.transfers != 1 {
		t.Fatal("copied twice")
	}
}

func TestDeferredCleanupSaveFailurePreservesCopiesForRetry(t *testing.T) {
	for _, stage := range []string{"completion", "cleanup-intent"} {
		t.Run(stage, func(t *testing.T) {
			p := &deferredProvider{require: "all"}
			store := &deferredStore{}
			s, out := deferredPrepare(t, p, store)
			for i := range out.Reqs {
				if _, err := deferredResolve(s, out, i); err != nil {
					t.Fatal(err)
				}
				if i == 2 {
					store.failAt = store.saves + 1
					if stage == "cleanup-intent" {
						store.failAt++
					}
				}
				deferredComplete(s, out, i)
			}
			if p.cleanups != 0 {
				t.Fatal("deleted before durable success/intent")
			}
			deferredComplete(s, out, 2)
			if p.cleanups != 1 {
				t.Fatal("safe cleanup retry failed")
			}
		})
	}
}

func TestDeferredCleanupErrorNeverPersistsSignedURL(t *testing.T) {
	p := &deferredProvider{require: "all", cleanupErr: errors.New("https://api.quark.cn/cleanup?token=private-cleanup-token")}
	store := &deferredStore{}
	s, out := deferredPrepare(t, p, store)
	for i := range out.Reqs {
		if _, err := deferredResolve(s, out, i); err != nil {
			t.Fatal(err)
		}
		deferredComplete(s, out, i)
	}
	if s.Transfers()[0].State != "cleanup_failed" || strings.Contains(string(store.data), "private-") {
		t.Fatal("lost cleanup receipt or persisted provider credentials")
	}
}

func TestDeferredConfirmedMembersResumeWhileAnotherTransferIsUncertain(t *testing.T) {
	p := &deferredProvider{require: "all"}
	state := &deferredStore{}
	s, out := deferredPrepare(t, p, state)
	if _, err := deferredResolve(s, out, 0); err != nil {
		t.Fatal(err)
	}

	p.partial = true
	if _, err := deferredResolve(s, out, 1); err == nil {
		t.Fatal("unconfirmed remote task was accepted")
	}
	s = reopenDeferred(s, p, state)
	r := s.Transfers()[0]
	if r.State != "transfer_failed" || r.PendingTasks["B"] != "task-B" || !slices.Equal(r.CreatedIDs, []string{"copy-A"}) {
		t.Fatal("lost the independent copy or task ID after restart", r)
	}
	p.partial = false
	if d, err := deferredResolve(s, out, 0); err != nil || !strings.HasSuffix(d.URL, "copy-A?token=private-download-token") {
		t.Fatal("a pending sibling blocked the confirmed copy", d, err)
	}
	deferredComplete(s, out, 0)
	if _, err := deferredResolve(s, out, 1); err == nil || p.transfers != 2 {
		t.Fatal("an unresolved task was submitted again", err)
	}

	// The previously unsubmitted C has its own authorization and can use the
	// positively identified folder without repeating either remote write.
	if d, err := deferredResolve(s, out, 2); err != nil || d.File.ID != "C" || p.transfers != 3 {
		t.Fatal("an unresolved task blocked an unsubmitted sibling", d, err)
	}
	deferredComplete(s, out, 2)
	item := out.Reqs[1]
	if err := s.Cleanup(context.Background(), nil, item.Req, out.BatchID); err == nil || p.cleanups != 0 {
		t.Fatal("an unresolved transfer enabled cleanup")
	}

	p.reconciled = map[string]string{"B": "copy-B"}
	// The ordinary existing task path does the read-only reconciliation.
	if d, err := deferredResolve(s, out, 1); err != nil || d.File.ID != "B" || d.File.Path != "Folder" || d.File.Size != 4 ||
		!strings.HasSuffix(d.URL, "copy-B?token=private-download-token") {
		t.Fatal("original task did not recover from its recorded task ID", d, err)
	}
	if err := s.Complete(context.Background(), nil, item.Req, item.Req.Extra.(*model.ReqExtra)); err != nil {
		t.Fatal(err)
	}
	if p.transfers != 3 || p.cleanups != 1 || s.Transfers()[0].State != "cleaned" {
		t.Fatal("copy was repeated or cleanup failed", p.transfers, p.cleanups, s.Transfers())
	}
}

func TestDeferredLegacyPartialReceiptSupportsVerifiedCopiesButPreservesUnknownWrites(t *testing.T) {
	p := &deferredProvider{require: "B"}
	state := &deferredStore{}
	s, out := deferredPrepare(t, p, state)
	b := s.batches[out.BatchID]
	b.State, b.AllowAutoTransfer, b.AllowTemporaryTransfer = "transfer_failed", true, false
	r := &model.TransferReceipt{
		Version: 2, BatchID: out.BatchID, Provider: b.Source.Provider, AccountID: b.AccountID,
		AccountConnectionID: b.AccountConnectionID, Source: b.Source, FolderID: "legacy-folder",
		State: "transfer_failed", Remaining: clone(b.Remaining), PendingTasks: map[string]string{"B": "legacy-task-B"},
	}
	if err := recordCreated(r, b.Files[0], "old-copy-A"); err != nil {
		t.Fatal(err)
	}
	s.transfers[out.BatchID] = r
	if err := s.persistLocked(); err != nil {
		t.Fatal(err)
	}
	s = reopenDeferred(s, p, state)
	d, err := deferredResolve(s, out, 0)
	if err != nil || !strings.HasSuffix(d.URL, "old-copy-A?token=private-download-token") {
		t.Fatal("legacy confirmed copy unavailable", d, err)
	}
	if _, err := deferredResolve(s, out, 1); err == nil || p.transfers != 0 {
		t.Fatal("legacy unresolved write was repeated", err)
	}
	if d, err := deferredResolve(s, out, 2); err != nil || !strings.HasSuffix(d.URL, "/C?token=private-download-token") {
		t.Fatal("legacy pending receipt blocked an original direct download", d, err)
	}
	if err := s.Cleanup(context.Background(), nil, out.Reqs[0].Req, out.BatchID); err == nil || p.cleanups != 0 {
		t.Fatal("uncertain legacy receipt enabled cleanup")
	}
}

func TestDeferredTemporaryBaiduSessionRequiresOperationConsent(t *testing.T) {
	p := &baiduCopyProvider{deferredProvider{require: "all"}}
	s := NewService(p)
	cap, err := s.Capture("", "", model.Capture{
		Provider: "baidu", SourcePage: "https://pan.baidu.com/s/1fixture", InstanceID: "browser", ContextID: "tab", AccountID: "original",
		Cookies: []model.Cookie{{Name: "BDUSS", Value: "fixture", Domain: ".baidu.com", Path: "/"}},
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, allow := range []bool{false, true} {
		out, err := s.PrepareWithOptions(context.Background(), nil, &base.Request{URL: cap.Source.URL}, cap.Source, cap.SessionID,
			[]model.File{{ID: "1", Name: "one"}}, nil, PrepareOptions{AllowTemporaryTransfer: allow})
		if err != nil {
			t.Fatal(err)
		}
		d, err := deferredResolve(s, out, 0)
		if !allow {
			adapterError(t, err, "transfer_consent_required")
			if p.transfers != 0 || len(s.Transfers()) != 0 {
				t.Fatal("temporary session bypassed operation consent")
			}
			continue
		}
		if err != nil || d.File.ID != "1" || p.transfers != 1 {
			t.Fatal("explicitly authorized copy could not use the matching temporary account", d, err)
		}
	}
}
