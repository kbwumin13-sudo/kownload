package netdisk

import (
	"context"
	"testing"

	"github.com/GopeedLab/gopeed/pkg/base"
)

func TestRememberedDownloadChoiceIsAccountScopedAndRevocable(t *testing.T) {
	store := &deferredStore{}
	p := &deferredProvider{}
	s := NewService(p)
	s.SetStateStore(store)
	cap := rememberedDeferredCapture(t, s)
	id := cap.AccountConnection.ID
	read := func(s *Service, want bool) {
		t.Helper()
		l, err := s.ListWithAccount(context.Background(), nil, &base.Request{}, cap.Source, "", "", id)
		if err != nil || l.TransferDefault == nil || *l.TransferDefault != want {
			t.Fatal("wrong transfer default", err)
		}
	}
	s.accounts[id].AllowAutoTransfer = true
	read(s, false)
	if _, err := s.SetAccountTransferPolicy(id, true); err != nil {
		t.Fatal(err)
	}
	reopened := reopenDeferred(s, p, store)
	read(reopened, true)
	store.failAt = store.saves + 1
	if _, err := reopened.SetAccountTransferPolicy(id, false); err == nil {
		t.Fatal("lost settings error")
	}
	read(reopened, true)
	if _, err := reopened.SetAccountTransferPolicy(id, false); err != nil {
		t.Fatal(err)
	}
	read(reopenDeferred(reopened, p, store), false)
	reopened.accounts[id].IdentityVerified = false
	if _, err := reopened.SetAccountTransferPolicy(id, true); err == nil {
		t.Fatal("enabled transfers without stable identity")
	}
	if p.transfers != 0 {
		t.Fatal("a preference caused a write")
	}
}

func TestPrepareAfterRestartRestoresNamedConnection(t *testing.T) {
	store := &deferredStore{}
	p := &deferredProvider{}
	s := NewService(p)
	s.SetStateStore(store)
	cap := rememberedDeferredCapture(t, s)
	fresh := reopenDeferred(s, p, store)
	ctx := context.Background()
	l, err := s.List(ctx, nil, &base.Request{}, cap.Source, cap.SessionID, "")
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"", "unknown", cap.AccountConnection.ID} {
		out, err := fresh.PrepareWithOptions(ctx, nil, &base.Request{}, cap.Source, cap.SessionID, l.Files[:1], nil, PrepareOptions{AccountConnectionID: id})
		if id != cap.AccountConnection.ID {
			if err == nil {
				t.Fatal("a missing or unknown account fell back to the default")
			}
			continue
		}
		if err != nil || len(out.Reqs) != 1 || fresh.batches[out.BatchID].AccountConnectionID != id || fresh.batches[out.BatchID].AllowTemporaryTransfer {
			t.Fatal("lost account binding or implicitly authorized transfer", err)
		}
	}
}
