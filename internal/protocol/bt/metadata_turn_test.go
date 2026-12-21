package bt

import (
	"context"
	"errors"
	"fmt"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
)

// These magnets have no tracker, DHT or available peer. Each queued lookup must
// take a turn without dropping any of the original torrents or timing them out.
func TestBTMetadataTurnsKeepLateSources(t *testing.T) {
	UseLoopbackClients(t, 30*time.Millisecond)
	old := backgroundDiscovery
	backgroundDiscovery = newMetadataGate(2, 75*time.Millisecond)
	t.Cleanup(func() { backgroundDiscovery = old })
	type pending struct {
		f    *Fetcher
		done chan error
	}
	var all []pending
	defer func() {
		for _, p := range all {
			p.f.CancelResolve()
		}
		for _, p := range all {
			select {
			case <-p.done:
			case <-time.After(time.Second):
				t.Error("lookup did not stop")
			}
			_ = p.f.Close()
		}
	}()
	dir := t.TempDir()
	for i := 1; i <= 5; i++ {
		f := buildFetcher().(*Fetcher)
		ch := make(chan error, 1)
		all = append(all, pending{f, ch})
		go func() {
			ch <- f.ResolveTask(context.Background(), &base.Request{URL: fmt.Sprintf("magnet:?xt=urn:btih:%040x", i)}, &base.Options{Path: dir})
		}()
	}
	waitUntil(t, "all lookups had an opportunity", func() bool { return SharedTorrents() == 5 })
	waitUntil(t, "two active turns", func() bool { return len(backgroundDiscovery.slots) == 2 })
	for _, p := range all {
		select {
		case err := <-p.done:
			t.Fatalf("lookup ended prematurely: %v", err)
		default:
		}
	}
}

func TestBTMetadataWaiterCancellationAndPreview(t *testing.T) {
	UseLoopbackClients(t, 40*time.Millisecond)
	original := backgroundDiscovery
	backgroundDiscovery = newMetadataGate(1, time.Minute)
	defer func() { backgroundDiscovery = original }()
	if !backgroundDiscovery.enter(context.Background(), nil) {
		t.Fatal("missing turn")
	}
	defer backgroundDiscovery.leave()
	f := buildFetcher().(*Fetcher)
	defer f.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- f.ResolveTask(ctx, &base.Request{URL: offlineMagnet}, nil) }()
	waitUntil(t, "a saturated discovery queue", func() bool { return backgroundDiscovery.waiting.Load() == 1 })
	if !f.discoveryQueued.Load() {
		t.Fatal("unreported discovery wait")
	}
	// The user must still be able to preview a magnet while all background
	// turns are in use. Its deadline applies to this preview only.
	preview := buildFetcher().(*Fetcher)
	defer preview.Close()
	if err := preview.ResolveContext(ctx, &base.Request{URL: offlineMagnet}, nil); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("preview: %v", err)
	}
	f.CancelResolve()
	if err := waitResolve(t, done); !errors.Is(err, context.Canceled) {
		t.Fatalf("cancel: %v", err)
	}
	if f.discoveryQueued.Load() || len(backgroundDiscovery.slots) != 1 || backgroundDiscovery.waiting.Load() != 0 || SharedTorrents() != 0 {
		t.Fatal("queued cancellation leaked a permit or native reference")
	}
}

func TestBTMetadataTurnReleaseAfterInvalidInput(t *testing.T) {
	UseLoopbackClients(t, 40*time.Millisecond)
	f := buildFetcher().(*Fetcher)
	defer f.Close()
	if err := f.ResolveTask(context.Background(), &base.Request{URL: "magnet:?xt=bad"}, nil); err == nil {
		t.Fatal("accepted invalid magnet")
	}
	if len(backgroundDiscovery.slots) != 0 {
		t.Fatal("parse error leaked a turn")
	}
}
