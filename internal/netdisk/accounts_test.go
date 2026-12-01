package netdisk

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/internal/controller"
	"github.com/GopeedLab/gopeed/internal/transfer"
	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

type memProtocolState struct {
	mu   sync.Mutex
	data []byte
}

func (m *memProtocolState) Load(v any) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if len(m.data) == 0 {
		return false, nil
	}
	return true, json.Unmarshal(m.data, v)
}

func (m *memProtocolState) Save(v any) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	m.data = b
	return nil
}

func (m *memProtocolState) Delete() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.data = nil
	return nil
}

type accountTestProvider struct {
	info               model.ProviderInfo
	verifyAccount      *VerifiedAccount
	verifyErr          error
	verifyFn           func(context.Context, *Session) (*VerifiedAccount, error)
	verifyCalls        atomic.Int32
	listFn             func(ctx context.Context, client *APIClient, ss *Session, src model.Source, cursor string) (*model.Listing, error)
	resolveFn          func(ctx context.Context, client *APIClient, ss *Session, src model.Source, f model.File) (*Download, error)
	transferFn         func(ctx context.Context, client *APIClient, ss *Session, src model.Source, files []model.File, batch string) (*model.TransferReceipt, error)
	reconcileFn        func(ctx context.Context, client *APIClient, ss *Session, r *model.TransferReceipt) (*model.TransferReceipt, error)
	cleanupErr         error
	cleanedBatches     []string
	lastListingSession *Session
}

func (p *accountTestProvider) Info() model.ProviderInfo { return p.info }

func (p *accountTestProvider) VerifyAccount(ctx context.Context, _ *APIClient, ss *Session) (*VerifiedAccount, error) {
	p.verifyCalls.Add(1)
	if p.verifyFn != nil {
		return p.verifyFn(ctx, ss)
	}
	if p.verifyErr != nil {
		return nil, p.verifyErr
	}
	return p.verifyAccount, nil
}

func (p *accountTestProvider) List(ctx context.Context, c *APIClient, s *Session, src model.Source, cursor string) (*model.Listing, error) {
	p.lastListingSession = clone(s)
	if p.listFn != nil {
		return p.listFn(ctx, c, s, src, cursor)
	}
	return &model.Listing{Files: []model.File{{ID: "file-" + src.ShareID, Name: src.ShareID + ".pdf", Size: 1024}}}, nil
}

func (p *accountTestProvider) Resolve(ctx context.Context, c *APIClient, s *Session, src model.Source, f model.File) (*Download, error) {
	if p.resolveFn != nil {
		return p.resolveFn(ctx, c, s, src, f)
	}
	return &Download{URL: "https://cdn.example/" + f.ID, File: f}, nil
}

func (p *accountTestProvider) Transfer(ctx context.Context, c *APIClient, s *Session, src model.Source, files []model.File, batch string) (*model.TransferReceipt, error) {
	if p.transferFn != nil {
		return p.transferFn(ctx, c, s, src, files, batch)
	}
	r := receipt(p, s, src, batch, "folder-"+batch, nil)
	_ = emitTransferProgress(ctx, TransferProgressEvent{FolderID: r.FolderID, Receipt: r})
	for _, f := range files {
		_ = emitTransferProgress(ctx, TransferProgressEvent{PendingFile: f.ID, PendingTask: "task-" + f.ID, Receipt: r})
		_ = recordCreated(r, f, "copy-"+f.ID)
		_ = emitTransferProgress(ctx, TransferProgressEvent{ClearPending: f.ID, Receipt: r})
	}
	return r, nil
}

func (p *accountTestProvider) ReconcileTransfer(ctx context.Context, c *APIClient, s *Session, r *model.TransferReceipt) (*model.TransferReceipt, error) {
	if p.reconcileFn != nil {
		return p.reconcileFn(ctx, c, s, r)
	}
	return clone(r), nil
}

func (p *accountTestProvider) Cleanup(_ context.Context, _ *APIClient, _ *Session, r *model.TransferReceipt) error {
	if p.cleanupErr != nil {
		return p.cleanupErr
	}
	p.cleanedBatches = append(p.cleanedBatches, r.BatchID)
	return nil
}

func TestPersistentAccountReusesAcrossDifferentShareAndRestart(t *testing.T) {
	for _, tc := range []struct {
		provider string
		host     string
		shareA   string
		shareB   string
		cookie   model.Cookie
	}{
		{"baidu", "pan.baidu.com", "https://pan.baidu.com/s/1shareA?pwd=aaaa", "https://pan.baidu.com/s/1shareB?pwd=bbbb", model.Cookie{Name: "BDUSS", Value: "secret-bduss", Domain: ".baidu.com", Path: "/", Secure: true}},
		{"quark", "pan.quark.cn", "https://pan.quark.cn/s/shareA?pwd=aaaa", "https://pan.quark.cn/s/shareB?pwd=bbbb", model.Cookie{Name: "__puus", Value: "secret-puus", Domain: ".quark.cn", Path: "/", Secure: true}},
	} {
		t.Run(tc.provider, func(t *testing.T) {
			state := &memProtocolState{}
			secrets := NewMemorySecretStore()
			p := &accountTestProvider{
				info:          model.ProviderInfo{ID: tc.provider, Name: tc.provider, Hosts: []string{tc.host}},
				verifyAccount: &VerifiedAccount{AccountID: "123456", IdentityVerified: true, DisplayName: "alice", SupportsPersist: true},
			}
			svc := NewService(p)
			svc.SetStateStore(state)
			svc.SetSecretStore(secrets)

			srcA, err := svc.Detect(tc.shareA)
			if err != nil {
				t.Fatal(err)
			}
			req, err := svc.RequestBrowserWithOptions(srcA, BrowserRequestOptions{
				RememberAccount:   true,
				AllowAutoTransfer: true,
			})
			if err != nil {
				t.Fatal(err)
			}
			claim, err := svc.Claim(srcA.URL+"?gopeed_request="+req.ID, "chrome-1", "chrome", "1:0:doc:0:store", req.ID)
			if err != nil || claim == nil {
				t.Fatalf("claim failed: %v", err)
			}
			capRes, err := svc.CaptureContext(context.Background(), controller.NewController(), req.ID, claim.Nonce, model.Capture{
				Provider:   tc.provider,
				SourcePage: srcA.URL,
				Browser:    "chrome",
				InstanceID: "chrome-1",
				ContextID:  "1:0:doc:0:store",
				Cookies:    []model.Cookie{tc.cookie},
				Share:      map[string]string{"stoken": "share-A-only-token", "seckey": "share-A-seckey"},
			})
			if err != nil || capRes.AccountConnection == nil {
				t.Fatalf("capture failed: res=%v err=%v", capRes, err)
			}
			if !capRes.AccountConnection.IsDefault || !capRes.AccountConnection.AllowAutoTransfer || capRes.AccountConnection.DisplayName != "alice" {
				t.Fatalf("unexpected saved account: %+v", capRes.AccountConnection)
			}
			// Verify raw protocol_state contains zero secrets!
			if strings.Contains(string(state.data), "secret-") || strings.Contains(string(state.data), "share-A-only-token") {
				t.Fatalf("secret or share token leaked into protocol_state: %s", string(state.data))
			}

			// Simulate complete app restart: close old service, construct fresh service from state + Keychain only.
			svc.Close()
			restarted := NewService(p)
			restarted.SetStateStore(state)
			restarted.SetSecretStore(secrets)

			srcB, err := restarted.Detect(tc.shareB)
			if err != nil {
				t.Fatal(err)
			}
			listing, err := restarted.List(context.Background(), controller.NewController(), &base.Request{URL: srcB.URL}, srcB, "", "")
			if err != nil {
				t.Fatalf("list new share B after restart failed: %v", err)
			}
			if listing.SessionID == "" || !listing.AccountRemembered || listing.AccountDisplayName != "alice" {
				t.Fatalf("did not reuse persisted account on share B: %+v", listing)
			}
			// Ensure share A tokens NEVER leaked into share B's session!
			if p.lastListingSession.Capture.Share["stoken"] != "" || p.lastListingSession.Capture.Share["seckey"] != "" {
				t.Fatalf("share A tokens leaked into share B: %+v", p.lastListingSession.Capture.Share)
			}
			if len(p.lastListingSession.Capture.Cookies) != 1 || p.lastListingSession.Capture.Cookies[0].Value != tc.cookie.Value {
				t.Fatalf("persisted auth cookie missing after restart: %+v", p.lastListingSession.Capture.Cookies)
			}

			// Prepare & Resolve on share B with one confirmation, zero browser sync.
			prep, err := restarted.PrepareWithOptions(context.Background(), controller.NewController(), &base.Request{URL: srcB.URL}, srcB, listing.SessionID, listing.Files, &base.Options{Path: "/tmp/out"}, PrepareOptions{OperationID: "op-b-1", AllowTemporaryTransfer: true})
			if err != nil || len(prep.Reqs) != 1 {
				t.Fatalf("prepare share B failed: %v", err)
			}
			extra := prep.Reqs[0].Req.Extra.(*model.ReqExtra)
			if !extra.Deferred || extra.AccountConnectionID != capRes.AccountConnection.ID {
				t.Fatalf("single-file share did not use unified deferred account path: %+v", extra)
			}
			dl, err := restarted.Resolve(context.Background(), controller.NewController(), prep.Reqs[0].Req, extra)
			if err != nil || dl == nil || dl.File.ID != listing.Files[0].ID {
				t.Fatalf("resolve share B failed: dl=%v err=%v", dl, err)
			}
		})
	}
}

func TestQuarkCookieRotationPersistsAndHandlesKeychainWriteFailure(t *testing.T) {
	state := &memProtocolState{}
	secrets := NewMemorySecretStore()
	p := &accountTestProvider{
		info:          model.ProviderInfo{ID: "quark", Name: "夸克网盘", Hosts: []string{"pan.quark.cn"}, APIHosts: []string{"drive-pc.quark.cn"}},
		verifyAccount: &VerifiedAccount{AccountID: "u-quark-1", IdentityVerified: true, DisplayName: "bob", SupportsPersist: true},
	}
	svc := NewService(p)
	svc.SetStateStore(state)
	svc.SetSecretStore(secrets)

	src, _ := svc.Detect("https://pan.quark.cn/s/share1")
	req, _ := svc.RequestBrowserWithOptions(src, BrowserRequestOptions{RememberAccount: true})
	claim, _ := svc.Claim(src.URL+"?gopeed_request="+req.ID, "chrome-1", "chrome", "1:0:d:0:s", req.ID)
	capRes, err := svc.CaptureContext(context.Background(), controller.NewController(), req.ID, claim.Nonce, model.Capture{
		Provider:   "quark",
		SourcePage: src.URL,
		Browser:    "chrome",
		InstanceID: "chrome-1",
		ContextID:  "1:0:d:0:s",
		Cookies:    []model.Cookie{{Name: "__puus", Value: "v1", Domain: ".quark.cn", Path: "/", Secure: true}},
	})
	if err != nil {
		t.Fatal(err)
	}
	connID := capRes.AccountConnection.ID
	rev := capRes.AccountConnection.AuthRevision

	// Simulate Keychain write failure during cookie rotation: must keep v2 in memory and mark pending_save.
	secrets.PutErr = errors.New("disk busy")
	svc.handleRotatedCookies(connID, "quark", rev, []model.Cookie{{Name: "__puus", Value: "v2-rotated", Domain: ".quark.cn", Path: "/", Secure: true}})
	acct, _ := svc.Account(connID)
	if acct.Status != AccountStatusPendingSave {
		t.Fatalf("expected pending_save on write failure, got %s", acct.Status)
	}
	// Fresh cookie is still used in-memory immediately!
	creds, _, err := svc.loadAccountCredentials(context.Background(), connID)
	if err != nil || creds.Cookies[0].Value != "v2-rotated" {
		t.Fatalf("lost rotated cookie in memory: %+v err=%v", creds, err)
	}
	coldPending := NewService(p)
	coldPending.SetStateStore(state)
	coldPending.SetSecretStore(secrets)
	if old, _, err := coldPending.loadAccountCredentials(context.Background(), connID); err == nil || old != nil {
		t.Fatalf("cold startup used credentials from before the failed rotation: err=%v", err)
	}

	// Once Keychain recovers, next load retries write and clears pending_save!
	secrets.PutErr = nil
	_, acctAfter, err := svc.loadAccountCredentials(context.Background(), connID)
	if err != nil || acctAfter.Status != AccountStatusActive {
		t.Fatalf("did not recover pending_save: status=%v err=%v", acctAfter, err)
	}

	// Restart service: must read v2-rotated from Keychain!
	svc.Close()
	restarted := NewService(p)
	restarted.SetStateStore(state)
	restarted.SetSecretStore(secrets)
	loaded, _, err := restarted.loadAccountCredentials(context.Background(), connID)
	if err != nil || loaded.Cookies[0].Value != "v2-rotated" {
		t.Fatalf("restarted service did not load rotated cookie: %+v err=%v", loaded, err)
	}
}

func TestVerifyNetworkErrorNeverRevokesAccount(t *testing.T) {
	state := &memProtocolState{}
	secrets := NewMemorySecretStore()
	p := &accountTestProvider{
		info:          model.ProviderInfo{ID: "baidu", Name: "百度网盘", Hosts: []string{"pan.baidu.com"}},
		verifyAccount: &VerifiedAccount{AccountID: "998877", IdentityVerified: true, DisplayName: "carol", SupportsPersist: true},
	}
	svc := NewService(p)
	svc.SetStateStore(state)
	svc.SetSecretStore(secrets)

	src, _ := svc.Detect("https://pan.baidu.com/s/1abc")
	req, _ := svc.RequestBrowserWithOptions(src, BrowserRequestOptions{RememberAccount: true})
	claim, _ := svc.Claim(src.URL+"?gopeed_request="+req.ID, "chrome-1", "chrome", "1:0:d:0:s", req.ID)
	capRes, err := svc.CaptureContext(context.Background(), controller.NewController(), req.ID, claim.Nonce, model.Capture{
		Provider: "baidu", SourcePage: src.URL, Browser: "chrome", InstanceID: "chrome-1", ContextID: "1:0:d:0:s",
		Cookies: []model.Cookie{{Name: "BDUSS", Value: "bduss-val", Domain: ".baidu.com", Path: "/", Secure: true}},
	})
	if err != nil {
		t.Fatal(err)
	}
	connID := capRes.AccountConnection.ID

	// Transient network error -> needs_verification, NOT revoked.
	p.verifyErr = Fail("network_error", "网络中断")
	acct, err := svc.VerifyAccountConnection(context.Background(), controller.NewController(), &base.Request{}, connID)
	if err == nil || acct.Status != AccountStatusNeedsVerification {
		t.Fatalf("network error should set needs_verification, got status=%v err=%v", acct, err)
	}

	// Explicit auth error -> revoked.
	p.verifyErr = LoginRequired("百度网盘")
	acct, err = svc.VerifyAccountConnection(context.Background(), controller.NewController(), &base.Request{}, connID)
	if err == nil || acct.Status != AccountStatusRevoked {
		t.Fatalf("auth error should revoke account, got status=%v err=%v", acct, err)
	}
}

func TestIdempotentPrepareOperationAndConflict(t *testing.T) {
	state := &memProtocolState{}
	p := &accountTestProvider{
		info: model.ProviderInfo{ID: "quark", Name: "夸克网盘", Hosts: []string{"pan.quark.cn"}},
	}
	svc := NewService(p)
	svc.SetStateStore(state)
	capRes, err := svc.Capture("", "", model.Capture{
		Provider: "quark", SourcePage: "https://pan.quark.cn/s/abc", InstanceID: "b", ContextID: "c", AccountID: "acct",
	})
	if err != nil {
		t.Fatal(err)
	}
	files := []model.File{{ID: "f1", Name: "one.pdf", Size: 100}}
	opts := &base.Options{Path: "/tmp/dir"}
	first, err := svc.PrepareWithOptions(context.Background(), controller.NewController(), &base.Request{URL: capRes.Source.URL}, capRes.Source, capRes.SessionID, files, opts, PrepareOptions{OperationID: "op-1"})
	if err != nil {
		t.Fatal(err)
	}
	// Replay with same operationId and same intent returns identical batchId.
	second, err := svc.PrepareWithOptions(context.Background(), controller.NewController(), &base.Request{URL: capRes.Source.URL}, capRes.Source, capRes.SessionID, files, opts, PrepareOptions{OperationID: "op-1"})
	if err != nil || second.BatchID != first.BatchID {
		t.Fatalf("idempotent replay mismatch: first=%v second=%v err=%v", first, second, err)
	}
	// Query read-only operation works.
	stored, err := svc.GetPreparedOperation("op-1")
	if err != nil || stored.Operation.BatchID != first.BatchID {
		t.Fatalf("GetPreparedOperation failed: %+v err=%v", stored, err)
	}
	// Different selection with same operationId returns operation_conflict.
	_, err = svc.PrepareWithOptions(context.Background(), controller.NewController(), &base.Request{URL: capRes.Source.URL}, capRes.Source, capRes.SessionID, []model.File{{ID: "f2", Name: "two.pdf", Size: 200}}, opts, PrepareOptions{OperationID: "op-1"})
	adapterError(t, err, "operation_conflict")
}

func TestBaiduVerificationKeepsBrowserRouteAndTransferRequiresConsent(t *testing.T) {
	state := &memProtocolState{}
	secrets := NewMemorySecretStore()
	var transferCalls atomic.Int32
	needsTransfer := false
	p := &accountTestProvider{
		info:          model.ProviderInfo{ID: "baidu", Name: "百度网盘", Hosts: []string{"pan.baidu.com"}},
		verifyAccount: &VerifiedAccount{AccountID: "424242", IdentityVerified: true, DisplayName: "dave", SupportsPersist: true},
		resolveFn: func(_ context.Context, _ *APIClient, _ *Session, src model.Source, f model.File) (*Download, error) {
			if src.ShareID != "" {
				if needsTransfer {
					return nil, TransferRequired()
				}
				return nil, Fail("verification_required", "百度网盘需要浏览器验证")
			}
			return &Download{URL: "https://d.baidupcs.com/" + f.ID, File: f}, nil
		},
		transferFn: func(ctx context.Context, _ *APIClient, s *Session, src model.Source, files []model.File, batch string) (*model.TransferReceipt, error) {
			transferCalls.Add(1)
			r := receipt(&baiduProvider{providerBase{model.ProviderInfo{ID: "baidu"}}}, s, src, batch, "folder-1", nil)
			_ = emitTransferProgress(ctx, TransferProgressEvent{FolderID: "folder-1", Receipt: r})
			for _, f := range files {
				_ = emitTransferProgress(ctx, TransferProgressEvent{PendingFile: f.ID, PendingTask: "async-7", Receipt: r})
				_ = recordCreated(r, f, "copy-"+f.ID)
				_ = emitTransferProgress(ctx, TransferProgressEvent{ClearPending: f.ID, Receipt: r})
			}
			return r, nil
		},
		cleanupErr: Fail("network_error", "清理接口超时"),
	}
	svc := NewService(p)
	svc.SetStateStore(state)
	svc.SetSecretStore(secrets)

	src, _ := svc.Detect("https://pan.baidu.com/s/1test?pwd=1234")
	req, _ := svc.RequestBrowserWithOptions(src, BrowserRequestOptions{RememberAccount: true, AllowAutoTransfer: true})
	claim, _ := svc.Claim(src.URL+"?gopeed_request="+req.ID, "chrome-1", "chrome", "1:0:d:0:s", req.ID)
	capRes, err := svc.CaptureContext(context.Background(), controller.NewController(), req.ID, claim.Nonce, model.Capture{
		Provider: "baidu", SourcePage: src.URL, Browser: "chrome", InstanceID: "chrome-1", ContextID: "1:0:d:0:s",
		Cookies: []model.Cookie{{Name: "BDUSS", Value: "bduss-val", Domain: ".baidu.com", Path: "/", Secure: true}},
	})
	if err != nil {
		t.Fatal(err)
	}
	prepare := func(allow bool) *Prepared {
		t.Helper()
		prep, err := svc.PrepareWithOptions(context.Background(), controller.NewController(), &base.Request{URL: src.URL}, src, capRes.SessionID,
			[]model.File{{ID: "100", Name: "doc.pdf", Size: 500}}, nil, PrepareOptions{AllowTemporaryTransfer: allow})
		if err != nil {
			t.Fatal(err)
		}
		return prep
	}
	verification := prepare(true)
	if _, err := deferredResolve(svc, verification, 0); err == nil || transferCalls.Load() != 0 {
		t.Fatal("Baidu -20 must require browser verification with zero transfers", err)
	} else {
		adapterError(t, err, "verification_required")
	}
	needsTransfer = true
	withoutConsent := prepare(false)
	if _, err := deferredResolve(svc, withoutConsent, 0); err == nil || transferCalls.Load() != 0 {
		t.Fatal("remembered account preference authorized an operation without consent", err)
	} else {
		adapterError(t, err, "transfer_consent_required")
	}
	prep := prepare(true)
	extra := prep.Reqs[0].Req.Extra.(*model.ReqExtra)
	dl, err := deferredResolve(svc, prep, 0)
	if err != nil || dl == nil || transferCalls.Load() != 1 {
		t.Fatalf("a necessary copy with operation consent failed: dl=%v err=%v transfers=%d", dl, err, transferCalls.Load())
	}

	// Complete succeeds locally even if remote cleanup fails, returning typed CleanupError.
	compErr := svc.Complete(context.Background(), controller.NewController(), prep.Reqs[0].Req, extra)
	var ce *CleanupError
	if !errors.As(compErr, &ce) {
		t.Fatalf("expected CleanupError on cleanup failure, got %v", compErr)
	}
	transfers := svc.Transfers()
	if len(transfers) != 1 || transfers[0].State != "cleanup_failed" || len(transfers[0].Remaining) != 0 {
		t.Fatalf("unexpected transfer receipt after cleanup failure: %+v", transfers)
	}
	// Retry cleanup after network recovers.
	p.cleanupErr = nil
	if err := svc.Cleanup(context.Background(), controller.NewController(), prep.Reqs[0].Req, prep.BatchID); err != nil {
		t.Fatalf("retry cleanup failed: %v", err)
	}
	if svc.Transfers()[0].State != "cleaned" {
		t.Fatalf("expected cleaned state after retry, got %+v", svc.Transfers()[0])
	}
}

func TestInterruptedTransferReconcilesWithoutDuplicateCopy(t *testing.T) {
	state := &memProtocolState{}
	secrets := NewMemorySecretStore()
	p := &accountTestProvider{
		info:          model.ProviderInfo{ID: "quark", Name: "夸克网盘", Hosts: []string{"pan.quark.cn"}},
		verifyAccount: &VerifiedAccount{AccountID: "u-q-2", IdentityVerified: true, DisplayName: "erin", SupportsPersist: true},
		resolveFn: func(_ context.Context, _ *APIClient, _ *Session, src model.Source, f model.File) (*Download, error) {
			if src.ShareID != "" {
				return nil, TransferRequired()
			}
			return &Download{URL: "https://cdn.quark.cn/" + f.ID, File: f}, nil
		},
		transferFn: func(ctx context.Context, _ *APIClient, s *Session, src model.Source, files []model.File, batch string) (*model.TransferReceipt, error) {
			r := receipt(&quarkProvider{providerBase: providerBase{model.ProviderInfo{ID: "quark"}}}, s, src, batch, "folder-9", nil)
			_ = emitTransferProgress(ctx, TransferProgressEvent{FolderID: "folder-9", Receipt: r})
			_ = emitTransferProgress(ctx, TransferProgressEvent{PendingFile: files[0].ID, PendingTask: "remote-task-99", Receipt: r})
			// Crash/timeout before polling completes!
			return r, Fail("transfer_timeout", "超时")
		},
		reconcileFn: func(_ context.Context, _ *APIClient, _ *Session, r *model.TransferReceipt) (*model.TransferReceipt, error) {
			out := clone(r)
			if out.PendingTasks["f1"] == "remote-task-99" {
				_ = recordCreated(out, model.File{ID: "f1", Name: "f1"}, "copy-f1")
				delete(out.PendingTasks, "f1")
			}
			return out, nil
		},
	}
	svc := NewService(p)
	svc.SetStateStore(state)
	svc.SetSecretStore(secrets)

	src, _ := svc.Detect("https://pan.quark.cn/s/interrupted")
	req, _ := svc.RequestBrowserWithOptions(src, BrowserRequestOptions{RememberAccount: true, AllowAutoTransfer: true})
	claim, _ := svc.Claim(src.URL+"?gopeed_request="+req.ID, "chrome-1", "chrome", "1:0:d:0:s", req.ID)
	capRes, _ := svc.CaptureContext(context.Background(), controller.NewController(), req.ID, claim.Nonce, model.Capture{
		Provider: "quark", SourcePage: src.URL, Browser: "chrome", InstanceID: "chrome-1", ContextID: "1:0:d:0:s",
		Cookies: []model.Cookie{{Name: "__puus", Value: "p1", Domain: ".quark.cn", Path: "/", Secure: true}},
	})
	prep, err := svc.PrepareWithOptions(context.Background(), controller.NewController(), &base.Request{URL: src.URL}, src, capRes.SessionID,
		[]model.File{{ID: "f1", Name: "report.pdf", Size: 2048}}, nil, PrepareOptions{AllowTemporaryTransfer: true})
	if err != nil {
		t.Fatal(err)
	}
	extra := prep.Reqs[0].Req.Extra.(*model.ReqExtra)
	if _, err := svc.Resolve(context.Background(), controller.NewController(), prep.Reqs[0].Req, extra); err == nil {
		t.Fatal("expected timeout error")
	}

	// Restart service: verify FolderID and PendingTasks survived restart!
	svc.Close()
	restarted := NewService(p)
	restarted.SetStateStore(state)
	restarted.SetSecretStore(secrets)
	transfers := restarted.Transfers()
	if len(transfers) != 1 || transfers[0].FolderID != "folder-9" || transfers[0].PendingTasks["f1"] != "remote-task-99" {
		t.Fatalf("pending transfer progress lost across restart: %+v", transfers)
	}
	// Reconcile read-only -> promotes batch to downloading!
	reconciled, err := restarted.ReconcileTransfer(context.Background(), controller.NewController(), &base.Request{}, prep.BatchID)
	if err != nil || reconciled.State != "downloading" || len(reconciled.CreatedIDs) != 1 {
		t.Fatalf("reconcile failed: %+v err=%v", reconciled, err)
	}
	// Now Resolve uses the confirmed copy without creating another transfer!
	dl, err := restarted.Resolve(context.Background(), controller.NewController(), prep.Reqs[0].Req, extra)
	if err != nil || dl == nil || dl.URL != "https://cdn.quark.cn/copy-f1" {
		t.Fatalf("resolve after reconcile failed: dl=%v err=%v", dl, err)
	}
}

func TestRemoveAccountDeletesSecretAndInvalidatesSessions(t *testing.T) {
	state := &memProtocolState{}
	secrets := NewMemorySecretStore()
	p := &accountTestProvider{
		info:          model.ProviderInfo{ID: "baidu", Name: "百度网盘", Hosts: []string{"pan.baidu.com"}},
		verifyAccount: &VerifiedAccount{AccountID: "777", IdentityVerified: true, DisplayName: "frank", SupportsPersist: true},
	}
	svc := NewService(p)
	svc.SetStateStore(state)
	svc.SetSecretStore(secrets)

	src, _ := svc.Detect("https://pan.baidu.com/s/1xyz")
	req, _ := svc.RequestBrowserWithOptions(src, BrowserRequestOptions{RememberAccount: true})
	claim, _ := svc.Claim(src.URL+"?gopeed_request="+req.ID, "chrome-1", "chrome", "1:0:d:0:s", req.ID)
	capRes, err := svc.CaptureContext(context.Background(), controller.NewController(), req.ID, claim.Nonce, model.Capture{
		Provider: "baidu", SourcePage: src.URL, Browser: "chrome", InstanceID: "chrome-1", ContextID: "1:0:d:0:s",
		Cookies: []model.Cookie{{Name: "BDUSS", Value: "top-secret", Domain: ".baidu.com", Path: "/", Secure: true}},
	})
	if err != nil {
		t.Fatal(err)
	}
	ref := capRes.AccountConnection.SecretRef
	if _, err := secrets.Get(context.Background(), ref); err != nil {
		t.Fatalf("secret not stored: %v", err)
	}
	if _, err := svc.RemoveAccount(context.Background(), capRes.AccountConnection.ID); err != nil {
		t.Fatalf("remove account failed: %v", err)
	}
	if _, err := secrets.Get(context.Background(), ref); !errors.Is(err, ErrSecretNotFound) {
		t.Fatalf("secret not deleted on account removal: %v", err)
	}
	if len(svc.Accounts()) != 0 {
		t.Fatalf("account metadata still present")
	}
	if _, err := svc.session("baidu", capRes.SessionID, ""); err == nil {
		t.Fatalf("in-memory session not invalidated after account removal")
	}
}

func TestBaiduAndQuarkVerifyAccountEndpoints(t *testing.T) {
	t.Run("baidu uinfo", func(t *testing.T) {
		p := adapterProvider(t, "baidu").(*baiduProvider)
		s := adapterSession("baidu")
		s.Capture.Tokens = nil
		s.Capture.Cookies = []model.Cookie{{Name: "BDUSS", Value: "cookie-val", Domain: ".baidu.com", Path: "/", Secure: true}}
		c := adapterClient(p, s, func(r *http.Request) (*http.Response, error) {
			if r.URL.Path == "/rest/2.0/xpan/nas" && r.URL.Query().Get("method") == "uinfo" {
				return adapterJSON(`{"errno":0,"uk":123456789,"baidu_name":"tester","netdisk_name":"测试百度"}`), nil
			}
			t.Fatalf("unexpected request: %s", r.URL)
			return nil, nil
		})
		v, err := p.VerifyAccount(context.Background(), c, s)
		if err != nil || !v.IdentityVerified || v.AccountID != "123456789" || v.DisplayName != "测试百度" {
			t.Fatalf("unexpected baidu verify result: %+v err=%v", v, err)
		}
	})

	t.Run("quark account info and member", func(t *testing.T) {
		p := adapterProvider(t, "quark").(*quarkProvider)
		s := adapterSession("quark")
		s.Capture.Cookies = []model.Cookie{{Name: "__puus", Value: "old-puus", Domain: ".quark.cn", Path: "/", Secure: true}}
		c := adapterClient(p, s, func(r *http.Request) (*http.Response, error) {
			switch r.URL.Path {
			case "/account/info":
				return adapterJSON(`{"success":true,"data":{"nickname":"夸克用户","mobilekps":"not-an-id"}}`), nil
			case "/1/clouddrive/member":
				resp := adapterJSON(`{"code":0,"data":{"member_type":"NORMAL","member_id":"not-proven","open_id":"not-proven"}}`)
				resp.Header.Set("Set-Cookie", "__puus=rotated-puus; Domain=.quark.cn; Path=/; Secure")
				return resp, nil
			}
			t.Fatalf("unexpected request: %s", r.URL)
			return nil, nil
		})
		var rotated []model.Cookie
		c.onCookiesUpdated = func(cookies []model.Cookie) { rotated = append(rotated, cookies...) }
		v, err := p.VerifyAccount(context.Background(), c, s)
		if err != nil || v.IdentityVerified || v.AccountID != "" || v.DisplayName != "夸克用户" || !v.SupportsPersist {
			t.Fatalf("unexpected quark verify result: %+v err=%v", v, err)
		}
		if len(rotated) != 1 || rotated[0].Name != "__puus" || rotated[0].Value != "rotated-puus" {
			t.Fatalf("did not capture rotated __puus cookie: %+v", rotated)
		}
	})
}

func claimRememberedAccount(t *testing.T, svc *Service, provider, url, connID, secret string) (*ClaimResult, model.Capture) {
	t.Helper()
	browserReq, err := svc.RequestBrowserWithOptions(model.Source{URL: url}, BrowserRequestOptions{
		RememberAccount: true, ReconnectAccountID: connID, AllowAutoTransfer: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	claim, err := svc.Claim(browserReq.Source.URL, "chrome-test", "chrome", "1:0:doc:0:store", browserReq.ID)
	if err != nil || claim == nil {
		t.Fatalf("claim=%v err=%v", claim, err)
	}
	return claim, model.Capture{
		Provider: provider, SourcePage: claim.Request.Source.URL, InstanceID: claim.Request.InstanceID,
		Browser: "chrome", ContextID: "1:0:doc:0:store", AccountID: "provider-owner",
		Cookies: []model.Cookie{{Name: "session", Value: secret, Domain: "pan." + provider + ".cn", Path: "/", Secure: true}},
	}
}

func captureRememberedAccount(t *testing.T, svc *Service, provider, url, connID, secret string) *CaptureResult {
	t.Helper()
	claim, capture := claimRememberedAccount(t, svc, provider, url, connID, secret)
	res, err := svc.CaptureContext(context.Background(), nil, claim.Request.ID, claim.Nonce, capture)
	if err != nil || res.AccountConnection == nil {
		t.Fatalf("capture result=%v err=%v", res, err)
	}
	return res
}

func requireAccountError(t *testing.T, err error, code string) {
	t.Helper()
	var typed *Error
	if !errors.As(err, &typed) || typed.Code != code {
		t.Fatalf("got %v, expected %s", err, code)
	}
}

func TestAccountReconnectRequiresSameVerifiedIdentityAndRefreshesTaskSession(t *testing.T) {
	ctx := context.Background()
	state, secrets := &memProtocolState{}, NewMemorySecretStore()
	p := &accountTestProvider{
		info:          model.ProviderInfo{ID: "quark", Name: "夸克网盘", Hosts: []string{"pan.quark.cn"}},
		verifyAccount: &VerifiedAccount{AccountID: "provider-owner", IdentityVerified: true, SupportsPersist: true},
		resolveFn: func(_ context.Context, _ *APIClient, ss *Session, _ model.Source, f model.File) (*Download, error) {
			return &Download{URL: "https://cdn.quark.cn/" + ss.Capture.Cookies[0].Value, File: f}, nil
		},
	}
	svc := NewService(p)
	svc.SetStateStore(state)
	svc.SetSecretStore(secrets)
	url := "https://pan.quark.cn/s/share"
	initial := captureRememberedAccount(t, svc, "quark", url, "", "old-cookie")
	initialConn := initial.AccountConnection
	for _, tc := range []struct {
		id, errorCode string
	}{
		{"", "account_identity_unverified"},
		{"another-owner", "account_mismatch"},
	} {
		p.verifyAccount = &VerifiedAccount{AccountID: tc.id, IdentityVerified: tc.id != "", SupportsPersist: true}
		claim, capture := claimRememberedAccount(t, svc, "quark", url, initialConn.ID, "foreign-cookie")
		_, err := svc.CaptureContext(ctx, nil, claim.Request.ID, claim.Nonce, capture)
		requireAccountError(t, err, tc.errorCode)
		status, err := svc.BrowserStatus(claim.Request.ID)
		if err != nil || status.State != "failed" || status.SessionID != "" {
			t.Fatalf("failed capture was exposed: status=%+v err=%v", status, err)
		}
	}
	current, _ := svc.Account(initialConn.ID)
	if current.AuthRevision != initialConn.AuthRevision || current.SecretRef != initialConn.SecretRef || len(svc.sessions) != 1 {
		t.Fatalf("failed identity check modified the connection or live sessions: %+v", current)
	}

	file := model.File{ID: "download", Name: "test.txt", Size: 1}
	prepared, err := svc.Prepare(ctx, nil, &base.Request{URL: url}, initial.Source, initial.SessionID, []model.File{file}, &base.Options{Path: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	item := prepared.Reqs[0]
	extra := item.Req.Extra.(*model.ReqExtra)
	p.verifyAccount = &VerifiedAccount{AccountID: "provider-owner", IdentityVerified: true, SupportsPersist: true}
	reconnected := captureRememberedAccount(t, svc, "quark", url, initialConn.ID, "new-cookie")
	newConn := reconnected.AccountConnection
	if newConn.ID != initialConn.ID || newConn.AuthRevision != initialConn.AuthRevision+1 || newConn.SecretRef == initialConn.SecretRef {
		t.Fatalf("bad reconnect metadata: %+v", newConn)
	}
	if _, err := svc.session("quark", initial.SessionID, ""); err == nil {
		t.Fatal("pre-rotation session remained eligible")
	}
	if _, err := secrets.Get(ctx, initialConn.SecretRef); !errors.Is(err, ErrSecretNotFound) {
		t.Fatalf("old secret was retained after committed rotation: %v", err)
	}
	lease := transfer.WithRecoveryLease(ctx, &transfer.RecoveryLease{Owner: stubRecoveryOwner{}, ParentContext: &transfer.ProtocolExecutionContext{}})
	restarted := NewService(p)
	restarted.SetStateStore(state)
	restarted.SetSecretStore(secrets)
	for _, service := range []*Service{svc, restarted} {
		dl, err := service.Resolve(lease, nil, item.Req, extra)
		if err != nil || dl == nil || dl.URL != "https://cdn.quark.cn/new-cookie" {
			t.Fatalf("same-account task failed to use current authorization: dl=%v err=%v", dl, err)
		}
	}
}

func TestAccountReconnectFencesStaleBrowserAndKeychainWrites(t *testing.T) {
	ctx := context.Background()
	state, secrets := &memProtocolState{}, NewMemorySecretStore()
	entered, release := make(chan struct{}), make(chan struct{})
	verified := &VerifiedAccount{AccountID: "provider-owner", IdentityVerified: true, SupportsPersist: true}
	p := &accountTestProvider{
		info: model.ProviderInfo{ID: "quark", Name: "夸克网盘", Hosts: []string{"pan.quark.cn"}},
		verifyFn: func(_ context.Context, ss *Session) (*VerifiedAccount, error) {
			if ss.Capture.Cookies[0].Value == "slow-cookie" {
				close(entered)
				<-release
			}
			return verified, nil
		},
	}
	svc := NewService(p)
	svc.SetStateStore(state)
	svc.SetSecretStore(secrets)
	url := "https://pan.quark.cn/s/share"
	initial := captureRememberedAccount(t, svc, "quark", url, "", "old-cookie").AccountConnection
	stale, captured := claimRememberedAccount(t, svc, "quark", url, initial.ID, "slow-cookie")
	later, laterCapture := claimRememberedAccount(t, svc, "quark", url, initial.ID, "old-pending-cookie")
	done := make(chan error, 1)
	go func() {
		_, err := svc.CaptureContext(ctx, nil, stale.Request.ID, stale.Nonce, captured)
		done <- err
	}()
	var once sync.Once
	finish := func() { once.Do(func() { close(release) }) }
	t.Cleanup(finish)
	select {
	case <-entered:
	case <-time.After(5 * time.Second):
		t.Fatal("blocked capture never attempted identity verification")
	}
	status, _ := svc.BrowserStatus(stale.Request.ID)
	if status.State != "capturing" || status.SessionID != "" {
		t.Fatalf("capture advertised a session before the credential commit: %+v", status)
	}
	winner := captureRememberedAccount(t, svc, "quark", url, initial.ID, "new-cookie").AccountConnection
	finish()
	requireAccountError(t, captureFailureAwait(t, done), "account_changed")
	_, err := svc.CaptureContext(ctx, nil, later.Request.ID, later.Nonce, laterCapture)
	requireAccountError(t, err, "account_changed")

	secrets.PutErr = errors.New("Keychain unavailable")
	claim, capture := claimRememberedAccount(t, svc, "quark", url, initial.ID, "failed-cookie")
	_, err = svc.CaptureContext(ctx, nil, claim.Request.ID, claim.Nonce, capture)
	requireAccountError(t, err, "keychain_write_failed")
	current, _ := svc.Account(initial.ID)
	if current.AuthRevision != winner.AuthRevision || current.SecretRef != winner.SecretRef {
		t.Fatalf("failed keychain write advanced metadata: %+v", current)
	}
	secrets.PutErr = nil

	// build 57 could save pending metadata at a newer revision while retaining
	// a keychain reference from the preceding revision.
	svc.mu.Lock()
	svc.accounts[initial.ID].AuthRevision++
	svc.accounts[initial.ID].Status = AccountStatusPendingSave
	err = svc.persistLocked()
	svc.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	restarted := NewService(p)
	restarted.SetStateStore(state)
	restarted.SetSecretStore(secrets)
	if creds, _, err := restarted.loadAccountCredentials(ctx, initial.ID); err == nil || creds != nil {
		t.Fatalf("cold startup used an old secret for pending metadata: creds=%v err=%v", creds != nil, err)
	}
	recovered := captureRememberedAccount(t, restarted, "quark", url, initial.ID, "recovered-cookie").AccountConnection
	if recovered.ID != initial.ID || recovered.AuthRevision != winner.AuthRevision+2 {
		t.Fatalf("reconnecting pending record did not preserve account: %+v", recovered)
	}
	wrong := filterReusableCredentials("quark", p.info, capture, "another-owner", recovered.AuthRevision)
	payload, err := json.Marshal(wrong)
	if err != nil {
		t.Fatal(err)
	}
	if err := secrets.Put(ctx, recovered.SecretRef, payload); err != nil {
		t.Fatal(err)
	}
	cold := NewService(p)
	cold.SetStateStore(state)
	cold.SetSecretStore(secrets)
	if creds, _, err := cold.loadAccountCredentials(ctx, initial.ID); err == nil || creds != nil {
		t.Fatalf("cold startup used a secret belonging to a different account: creds=%v err=%v", creds != nil, err)
	}
}

func TestUnverifiedQuarkCannotCreateOrRebindOwnedCopies(t *testing.T) {
	ctx := context.Background()
	state, secrets := &memProtocolState{}, NewMemorySecretStore()
	p := &accountTestProvider{
		info:          model.ProviderInfo{ID: "quark", Name: "夸克网盘", Hosts: []string{"pan.quark.cn"}},
		verifyAccount: &VerifiedAccount{SupportsPersist: true},
	}
	svc := NewService(p)
	svc.SetStateStore(state)
	svc.SetSecretStore(secrets)
	url := "https://pan.quark.cn/s/share"
	cap := captureRememberedAccount(t, svc, "quark", url, "", "old-cookie")
	ss, _ := svc.session("quark", cap.SessionID, "")
	extra := &model.ReqExtra{Provider: "quark", Source: cap.Source, AccountID: ss.Capture.AccountID, AccountConnectionID: ss.AccountConnectionID, SessionID: ss.ID}
	svc.mu.Lock()
	canCopy := svc.canAutoTransferLocked(ss, extra.AccountConnectionID, extra.AccountID)
	svc.mu.Unlock()
	if canCopy {
		t.Fatal("unverified Quark login was eligible to create an owned copy")
	}
	if _, err := svc.recoverySession(ctx, extra.Provider, extra.SessionID, extra.AccountID, extra.AccountConnectionID); err != nil {
		t.Fatalf("original exact live session could not recover its legacy copy: %v", err)
	}
	for _, v := range []*VerifiedAccount{{SupportsPersist: true}, {AccountID: "new-owner", IdentityVerified: true, SupportsPersist: true}} {
		p.verifyAccount = v
		claim, capture := claimRememberedAccount(t, svc, "quark", url, ss.AccountConnectionID, "other-cookie")
		_, err := svc.CaptureContext(ctx, nil, claim.Request.ID, claim.Nonce, capture)
		requireAccountError(t, err, "account_identity_unverified")
	}
	restarted := NewService(p)
	restarted.SetStateStore(state)
	restarted.SetSecretStore(secrets)
	if _, err := restarted.accountSessionForTask(ctx, extra, extra.AccountConnectionID, false); err != nil {
		t.Fatalf("the original persistent credential cannot be used for direct download: %v", err)
	}
	if acct, err := restarted.VerifyAccountConnection(ctx, nil, nil, ss.AccountConnectionID); err != nil || acct.IdentityVerified {
		t.Fatalf("online check implicitly replaced the legacy account tag: acct=%v err=%v", acct, err)
	}
	if _, err := restarted.accountSessionForTask(ctx, extra, extra.AccountConnectionID, true); err == nil {
		t.Fatal("old owned copy accepted without stable verified owner proof")
	}
}

type stubRecoveryOwner struct{}

func (stubRecoveryOwner) CheckRecovery(transfer.RecoveryToken) error { return nil }
func (stubRecoveryOwner) RetryRecovery(context.Context, transfer.RecoveryToken, uint64, string, []string) (*transfer.RecoveryPermit, error) {
	return nil, nil
}
func (stubRecoveryOwner) FinishRecovery(context.Context, transfer.RecoveryToken, uint64, string) error {
	return nil
}

func TestManagedRecoveryLeaseUnverifiedQuarkAndRestartResume(t *testing.T) {
	leaseCtx := transfer.WithRecoveryLease(context.Background(), &transfer.RecoveryLease{
		Token:         transfer.RecoveryToken{TaskID: "t-managed", Episode: "ep-1", Generation: 1, SourceRevision: 1},
		Owner:         stubRecoveryOwner{},
		ParentContext: &transfer.ProtocolExecutionContext{},
	})

	t.Run("unverified quark account resolves new share under recovery lease after restart", func(t *testing.T) {
		state := &memProtocolState{}
		secrets := NewMemorySecretStore()
		p := &accountTestProvider{
			info:          model.ProviderInfo{ID: "quark", Name: "夸克网盘", Hosts: []string{"pan.quark.cn"}},
			verifyAccount: &VerifiedAccount{AccountID: "", IdentityVerified: false, DisplayName: "夸克用户", SupportsPersist: true},
			listFn: func(_ context.Context, _ *APIClient, _ *Session, src model.Source, _ string) (*model.Listing, error) {
				return &model.Listing{Source: src, Files: []model.File{{ID: "qf1", Name: "doc.pdf", Size: 100}}}, nil
			},
			resolveFn: func(_ context.Context, _ *APIClient, _ *Session, _ model.Source, f model.File) (*Download, error) {
				return &Download{URL: "https://cdn.quark.cn/" + f.ID, File: f}, nil
			},
		}
		svc1 := NewService(p)
		svc1.SetStateStore(state)
		svc1.SetSecretStore(secrets)

		srcA, _ := svc1.Detect("https://pan.quark.cn/s/shareA")
		req, _ := svc1.RequestBrowserWithOptions(srcA, BrowserRequestOptions{RememberAccount: true, AllowAutoTransfer: true})
		claim, _ := svc1.Claim(srcA.URL+"?gopeed_request="+req.ID, "chrome-1", "chrome", "1:0:d:0:s", req.ID)
		capRes, err := svc1.CaptureContext(context.Background(), controller.NewController(), req.ID, claim.Nonce, model.Capture{
			Provider: "quark", SourcePage: srcA.URL, Browser: "chrome", InstanceID: "chrome-1", ContextID: "1:0:d:0:s",
			Cookies: []model.Cookie{{Name: "__puus", Value: "secret-puus", Domain: ".quark.cn", Path: "/", Secure: true}},
		})
		if err != nil {
			t.Fatalf("capture failed: %v", err)
		}
		if capRes.AccountConnection.IdentityVerified || capRes.AccountConnection.AccountID != "" {
			t.Fatalf("expected unverified quark metadata without synthetic public AccountID: %+v", capRes.AccountConnection)
		}

		// Simulate app restart.
		svc2 := NewService(p)
		svc2.SetStateStore(state)
		svc2.SetSecretStore(secrets)

		srcB, _ := svc2.Detect("https://pan.quark.cn/s/shareB")
		listing, err := svc2.ListWithAccount(context.Background(), controller.NewController(), &base.Request{URL: srcB.URL}, srcB, "", "", "")
		if err != nil {
			t.Fatalf("list shareB failed: %v", err)
		}
		prep, err := svc2.PrepareWithOptions(context.Background(), controller.NewController(), &base.Request{URL: srcB.URL}, srcB, listing.SessionID, listing.Files, &base.Options{Path: "/tmp"}, PrepareOptions{OperationID: "op-q-1"})
		if err != nil || len(prep.Reqs) != 1 {
			t.Fatalf("prepare shareB failed: %+v err=%v", prep, err)
		}
		extra := prep.Reqs[0].Req.Extra.(*model.ReqExtra)
		if extra.AccountID == "" {
			t.Fatalf("expected non-empty local equality tag on ReqExtra.AccountID")
		}
		dl, err := svc2.Resolve(leaseCtx, controller.NewController(), prep.Reqs[0].Req, extra)
		if err != nil || dl == nil || dl.URL != "https://cdn.quark.cn/qf1" {
			t.Fatalf("resolve under recovery lease failed: dl=%+v err=%v", dl, err)
		}
		// Simulate a second restart (in-memory session gone) while resuming the same non-copy share task.
		svc3 := NewService(p)
		svc3.SetStateStore(state)
		svc3.SetSecretStore(secrets)
		dl2, err := svc3.Resolve(leaseCtx, controller.NewController(), prep.Reqs[0].Req, extra)
		if err != nil || dl2 == nil || dl2.URL != "https://cdn.quark.cn/qf1" {
			t.Fatalf("post-restart resume under recovery lease failed: dl=%+v err=%v", dl2, err)
		}
		if err := svc3.Complete(leaseCtx, controller.NewController(), prep.Reqs[0].Req, extra); err != nil {
			t.Fatalf("post-restart complete under recovery lease failed: %v", err)
		}
	})

	t.Run("verified baidu transfer resumes and cleans up after restart under recovery lease", func(t *testing.T) {
		state := &memProtocolState{}
		secrets := NewMemorySecretStore()
		p := &accountTestProvider{
			info:          model.ProviderInfo{ID: "baidu", Name: "百度网盘", Hosts: []string{"pan.baidu.com"}},
			verifyAccount: &VerifiedAccount{AccountID: "1399881163", IdentityVerified: true, DisplayName: "alice", SupportsPersist: true},
			listFn: func(_ context.Context, _ *APIClient, _ *Session, src model.Source, _ string) (*model.Listing, error) {
				return &model.Listing{Source: src, Files: []model.File{{ID: "bf1", Name: "fw.zip", Size: 2048}}}, nil
			},
			resolveFn: func(_ context.Context, _ *APIClient, _ *Session, src model.Source, f model.File) (*Download, error) {
				if src.ShareID != "" {
					return nil, TransferRequired()
				}
				return &Download{URL: "https://cdn.baidu.com/" + f.ID, File: f}, nil
			},
			transferFn: func(ctx context.Context, _ *APIClient, s *Session, src model.Source, files []model.File, batch string) (*model.TransferReceipt, error) {
				r := receipt(&baiduProvider{providerBase: providerBase{model.ProviderInfo{ID: "baidu"}}}, s, src, batch, "folder-b", nil)
				for _, f := range files {
					if err := recordCreated(r, f, "copy-"+f.ID); err != nil {
						return nil, err
					}
				}
				return r, nil
			},
		}
		svc1 := NewService(p)
		svc1.SetStateStore(state)
		svc1.SetSecretStore(secrets)

		srcA, _ := svc1.Detect("https://pan.baidu.com/s/1connect")
		req, _ := svc1.RequestBrowserWithOptions(srcA, BrowserRequestOptions{RememberAccount: true, AllowAutoTransfer: true})
		claim, _ := svc1.Claim(srcA.URL+"?gopeed_request="+req.ID, "chrome-1", "chrome", "1:0:d:0:s", req.ID)
		_, err := svc1.CaptureContext(context.Background(), controller.NewController(), req.ID, claim.Nonce, model.Capture{
			Provider: "baidu", SourcePage: srcA.URL, Browser: "chrome", InstanceID: "chrome-1", ContextID: "1:0:d:0:s",
			Cookies: []model.Cookie{{Name: "BDUSS", Value: "secret-bduss", Domain: ".baidu.com", Path: "/", Secure: true}},
		})
		if err != nil {
			t.Fatalf("capture failed: %v", err)
		}

		srcB, _ := svc1.Detect("https://pan.baidu.com/s/1newshare")
		listing, err := svc1.ListWithAccount(context.Background(), controller.NewController(), &base.Request{URL: srcB.URL}, srcB, "", "", "")
		if err != nil {
			t.Fatalf("list failed: %v", err)
		}
		prep, err := svc1.PrepareWithOptions(context.Background(), controller.NewController(), &base.Request{URL: srcB.URL}, srcB, listing.SessionID, listing.Files, &base.Options{Path: "/tmp"}, PrepareOptions{OperationID: "op-b-1", AllowTemporaryTransfer: true})
		if err != nil {
			t.Fatalf("prepare failed: %v", err)
		}
		extra := prep.Reqs[0].Req.Extra.(*model.ReqExtra)
		// First Resolve triggers tracked transfer.
		if _, err := svc1.Resolve(leaseCtx, controller.NewController(), prep.Reqs[0].Req, extra); err != nil {
			t.Fatalf("initial resolve/transfer failed: %v", err)
		}

		// Restart before completion; memory sessions are gone.
		svc2 := NewService(p)
		svc2.SetStateStore(state)
		svc2.SetSecretStore(secrets)

		dl, err := svc2.Resolve(leaseCtx, controller.NewController(), prep.Reqs[0].Req, extra)
		if err != nil || dl == nil || dl.URL != "https://cdn.baidu.com/copy-bf1" {
			t.Fatalf("post-restart copy resolve failed: dl=%+v err=%v", dl, err)
		}
		if err := svc2.Complete(leaseCtx, controller.NewController(), prep.Reqs[0].Req, extra); err != nil {
			t.Fatalf("post-restart complete + cleanup failed: %v", err)
		}
		if len(p.cleanedBatches) != 1 {
			t.Fatalf("expected 1 cleanup call after restart, got %d", len(p.cleanedBatches))
		}

		// Legacy task without AccountConnectionID must still fail closed under RecoveryLease.
		legacyExtra := clone(extra)
		legacyExtra.AccountConnectionID = ""
		legacyExtra.SessionID = "gone-session"
		if _, err := svc2.managedAccountSession(leaseCtx, legacyExtra, "", false); err == nil {
			t.Fatalf("expected legacy task without AccountConnectionID to fail closed under RecoveryLease")
		}
	})
}
