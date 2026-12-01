//go:build darwin && cgo

package netdisk

import (
	"bytes"
	"context"
	"errors"
	"os/exec"
	"testing"
)

func TestDarwinKeychainStoreRoundTripAndCleanup(t *testing.T) {
	store := newDarwinKeychainStoreWithService("io.github.kbwumin13-sudo.kownload.netdisk.test." + randomID()[:12])
	ref := "acct-" + randomID()[:12]
	ctx := context.Background()
	defer func() { _ = store.Delete(ctx, ref) }()

	if _, err := store.Get(ctx, ref); !errors.Is(err, ErrSecretNotFound) {
		t.Fatalf("expected ErrSecretNotFound before put, got %v", err)
	}
	first := []byte(`{"version":1,"cookies":[{"name":"BDUSS","value":"v1"}]}`)
	if err := store.Put(ctx, ref, first); err != nil {
		if errors.Is(err, ErrKeychainLocked) {
			t.Skip("macOS keychain locked in test environment")
		}
		t.Fatalf("keychain put failed: %v", err)
	}
	got, err := store.Get(ctx, ref)
	if err != nil {
		t.Fatalf("keychain get failed: %v", err)
	}
	if !bytes.Equal(got, first) {
		t.Fatalf("keychain mismatch: got %q want %q", got, first)
	}
	second := []byte(`{"version":1,"cookies":[{"name":"__puus","value":"v2-rotated"}]}`)
	if err := store.Put(ctx, ref, second); err != nil {
		t.Fatalf("keychain update failed: %v", err)
	}
	got, err = store.Get(ctx, ref)
	if err != nil || !bytes.Equal(got, second) {
		t.Fatalf("keychain updated mismatch: got=%q err=%v", got, err)
	}
	if err := store.Delete(ctx, ref); err != nil {
		t.Fatalf("keychain delete failed: %v", err)
	}
	if err := store.Delete(ctx, ref); err != nil {
		t.Fatalf("idempotent keychain delete failed: %v", err)
	}
	if _, err := store.Get(ctx, ref); !errors.Is(err, ErrSecretNotFound) {
		t.Fatalf("expected ErrSecretNotFound after delete, got %v", err)
	}
}

func TestDarwinKeychainStoreNonInteractiveOnForeignACL(t *testing.T) {
	service := "io.github.kbwumin13-sudo.kownload.netdisk.test." + randomID()[:12]
	ref := "foreign-" + randomID()[:12]
	if out, err := exec.Command("security", "add-generic-password", "-s", service, "-a", ref, "-w", "from-security-cli").CombinedOutput(); err != nil {
		t.Skipf("cannot create foreign keychain item: %v (%s)", err, string(out))
	}
	defer func() {
		_ = exec.Command("security", "delete-generic-password", "-s", service, "-a", ref).Run()
	}()

	store := newDarwinKeychainStoreWithService(service)
	ctx := context.Background()
	// Reading an item owned by another binary must fail fast without hanging on SecurityAgent.
	_, err := store.Get(ctx, ref)
	if !errors.Is(err, ErrKeychainLocked) {
		t.Fatalf("expected ErrKeychainLocked on foreign-ACL read, got %v", err)
	}
	// Updating the same foreign-ACL ref must also fail fast rather than silently keeping a stale ACL.
	if err := store.Put(ctx, ref, []byte(`{"stale":true}`)); !errors.Is(err, ErrKeychainLocked) {
		t.Fatalf("expected ErrKeychainLocked on foreign-ACL put, got %v", err)
	}
	// Rotating to a new revision ref (as reconnect does) must succeed and read back cleanly.
	rotatedRef := ref + "-r2"
	defer func() { _ = store.Delete(ctx, rotatedRef) }()
	if err := store.Put(ctx, rotatedRef, []byte(`{"rebound":true}`)); err != nil {
		t.Fatalf("expected Put to rotated ref to succeed, got %v", err)
	}
	got, err := store.Get(ctx, rotatedRef)
	if err != nil || string(got) != `{"rebound":true}` {
		t.Fatalf("expected rotated item to read cleanly, got=%q err=%v", string(got), err)
	}
}
