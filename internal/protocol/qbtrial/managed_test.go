//go:build darwin

package qbtrial

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestManagedInputAndBinding(t *testing.T) {
	uri := "magnet:?xt=urn:btih:" + strings.Repeat("a", 40)
	for _, suffix := range []string{"&tr=https://test.invalid", "&xt=invalid", "&dn=x&dn=y", "&x.pe=127.0.0.1", "&xs=file:///tmp", "&ws=http://test.invalid"} {
		if _, err := publicHash(uri + suffix); err == nil {
			t.Fatalf("accepted extra magnet parameter %s", suffix)
		}
	}
	uri += "&dn=Linux"
	r, err := Reserve(t.TempDir(), uri)
	if err != nil {
		t.Fatal(err)
	}
	if err = r.Check(uri, r.Root); err != nil {
		t.Fatal(err)
	}
	if err = os.Symlink(t.TempDir(), filepath.Join(r.Root, "child")); err != nil {
		t.Fatal(err)
	}
	if r.Check(uri, r.Root) == nil {
		t.Fatal("linked child")
	}
	if err = os.Rename(r.Root, r.Root+"-moved"); err != nil {
		t.Fatal(err)
	}
	if err = os.Mkdir(r.Root, 0700); err != nil {
		t.Fatal(err)
	}
	if r.Check(uri, r.Root) == nil {
		t.Fatal("replaced directory")
	}
}

func TestManagedSlotCancellation(t *testing.T) {
	engineSlot <- struct{}{}
	defer func() { <-engineSlot }()
	f := Managed(&Reservation{}).Build().(*Fetcher)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Millisecond)
	defer cancel()
	if err := f.ResolveTask(ctx, nil, nil); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	if len(engineSlot) != 1 {
		t.Fatal("cancelled waiter released another task's slot")
	}
}
