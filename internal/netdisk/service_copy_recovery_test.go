package netdisk

import (
	"context"
	"testing"

	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

type baiduCopyProvider struct{ deferredProvider }

func (*baiduCopyProvider) Info() model.ProviderInfo {
	return model.ProviderInfo{ID: "baidu", Name: "百度网盘", Hosts: []string{"pan.baidu.com"}}
}

func TestBaiduCopyRecoveryKeepsOriginalTasksAndScopesCloudWrite(t *testing.T) {
	const shareURL = "https://pan.baidu.com/s/1fixture"
	ctx := context.Background()
	provider := &baiduCopyProvider{}
	service := NewService(provider)
	store := &deferredStore{}
	service.SetStateStore(store)
	source, err := service.Detect(shareURL)
	if err != nil {
		t.Fatal(err)
	}
	browser := func(service *Service, secret string, explicit bool) string {
		t.Helper()
		capture := model.Capture{Provider: "baidu", AccountID: "account-" + secret,
			SourcePage: shareURL, InstanceID: "browser", ContextID: "tab",
			Cookies: []model.Cookie{{Name: "BDUSS", Domain: ".baidu.com", Value: secret, Path: "/"}}}
		var requestID, nonce string
		if explicit {
			request, err := service.RequestBrowser(source, capture.InstanceID)
			if err != nil {
				t.Fatal(err)
			}
			claim, err := service.Claim(shareURL, capture.InstanceID, "Chrome", capture.ContextID)
			if err != nil || claim == nil {
				t.Fatalf("claim failed: %v", err)
			}
			requestID, nonce = request.ID, claim.Nonce
		}
		result, err := service.Capture(requestID, nonce, capture)
		if err != nil {
			t.Fatal(err)
		}
		return result.SessionID
	}
	original := browser(service, "original", false)
	prepared, err := service.Prepare(ctx, nil, &base.Request{URL: shareURL}, source, original,
		[]model.File{{ID: "folder", Name: "directory", IsDir: true}}, &base.Options{Path: "/original"})
	if err != nil || len(prepared.Reqs) != 3 {
		t.Fatalf("prepare failed: %v", err)
	}
	req := prepared.Reqs[0].Req
	first := req.Extra.(*model.ReqExtra)
	second := prepared.Reqs[1].Req.Extra.(*model.ReqExtra)
	if err := service.AuthorizeBaiduCopy(original, []*model.ReqExtra{first}); err == nil {
		t.Fatal("passive capture authorized a copy")
	}
	fresh := browser(service, "fresh", true)
	if err := service.AuthorizeBaiduCopy(fresh, []*model.ReqExtra{first}); err != nil {
		t.Fatal(err)
	}
	if provider.transfers != 0 {
		t.Fatal("authorization performed an external write")
	}

	// Reopen the durable manifest, require a same-account capture, then run
	// only the first original file through the real deferred-copy scheduler.
	reopened := NewService(provider)
	reopened.SetStateStore(store)
	browser(reopened, "other", true)
	if _, err := reopened.Resolve(ctx, nil, req, first); err == nil || provider.transfers != 0 {
		t.Fatal("other account could write the authorized copy")
	}
	fresh = browser(reopened, "fresh", true)
	if err := reopened.AuthorizeBaiduCopy(fresh, []*model.ReqExtra{first}); err != nil {
		t.Fatal(err)
	}
	d, err := reopened.Resolve(ctx, nil, req, first)
	if err != nil || d.File.ID != first.File.ID || provider.transfers != 1 ||
		len(provider.transferFiles) != 1 || provider.transferFiles[0].ID != first.File.ID {
		t.Fatalf("did not recover just the selected original: %v", err)
	}
	if _, err := reopened.Resolve(ctx, nil, req, first); err != nil || provider.transfers != 1 {
		t.Fatalf("retry duplicated a copy: %v", err)
	}
	if err := reopened.Complete(ctx, nil, req, first); err != nil || provider.cleanups != 1 {
		t.Fatalf("verified copy was not cleaned: %v", err)
	}
	if first.BatchID != prepared.BatchID || first.SessionID != original || prepared.Reqs[0].Opts.Path != "/original" {
		t.Fatal("original task recipe changed")
	}
	if err := reopened.AuthorizeBaiduCopy("", []*model.ReqExtra{second}); err != nil {
		t.Fatalf("could not reuse the confirmed batch login: %v", err)
	}

	oldID := reopened.batches[prepared.BatchID].CopyGroups[second.File.ID]
	oldGroup := reopened.batches[oldID]
	oldGroup.State = "transfer_failed"
	oldReceipt := &model.TransferReceipt{
		BatchID: oldID, Provider: "baidu", AccountID: oldGroup.AccountID, Source: source,
		FolderID: "old-account-folder", State: "transfer_failed", CreatedIDs: []string{"old-account-copy"},
	}
	reopened.transfers[oldID] = oldReceipt
	switched := browser(reopened, "new-account", true)
	if err := reopened.AuthorizeBaiduCopy(switched, []*model.ReqExtra{second}); err == nil {
		t.Fatal("could change account while an earlier copy was recorded")
	}
	oldReceipt.CreatedIDs = nil
	if err := reopened.AuthorizeBaiduCopy(switched, []*model.ReqExtra{second}); err == nil {
		t.Fatal("an empty receipt does not prove that the previous copy was rejected")
	}
	oldGroup.TransferAttempts = map[string]string{second.File.ID: "rejected"}
	oldReceipt.PendingTasks = map[string]string{second.File.ID: "task-pending"}
	if err := reopened.AuthorizeBaiduCopy(switched, []*model.ReqExtra{second}); err == nil {
		t.Fatal("a pending remote task prevented an account switch")
	}
	oldReceipt.PendingTasks = nil
	if err := reopened.AuthorizeBaiduCopy(switched, []*model.ReqExtra{second}); err != nil {
		t.Fatalf("could not select a fresh account after a confirmed rejection: %v", err)
	}
	newID := reopened.batches[prepared.BatchID].CopyGroups[second.File.ID]
	if newID == oldID || reopened.batches[oldID] != oldGroup || reopened.transfers[oldID] != oldReceipt ||
		oldReceipt.State != "transfer_failed" || provider.transfers != 1 {
		t.Fatal("changing account modified the earlier receipt or performed a cloud write")
	}
	secondReq := prepared.Reqs[1].Req
	if _, err := reopened.Resolve(ctx, nil, secondReq, second); err != nil || provider.transfers != 2 {
		t.Fatalf("original task could not use the new copy group: %v", err)
	}
}
