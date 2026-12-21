package download

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	httpProtocol "github.com/GopeedLab/gopeed/internal/protocol/http"
	"github.com/GopeedLab/gopeed/pkg/base"
)

type discoveryManager struct {
	restorePrepareManager
	pending chan *discoveryFetcher
}
type discoveryFetcher struct {
	*restorePrepareFetcher
	ready chan struct{}
}

func (m *discoveryManager) Build() fetcher.Fetcher {
	f := &discoveryFetcher{restorePrepareFetcher: &restorePrepareFetcher{meta: &fetcher.FetcherMeta{}, entered: make(chan error, 1), paused: make(chan struct{}), done: make(chan error, 1)}, ready: make(chan struct{})}
	m.pending <- f
	return f
}
func (m *discoveryManager) ParseName(string) string { return "magnet" }
func (f *discoveryFetcher) Close() error            { return f.Pause() }
func (f *discoveryFetcher) ResolveTask(ctx context.Context, req *base.Request, opts *base.Options) error {
	f.entered <- ctx.Err()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-f.ready:
		f.meta = &fetcher.FetcherMeta{Req: req, Opts: opts, Res: &base.Resource{Files: []*base.FileInfo{{Name: "test", Size: 10}}}}
		return nil
	}
}
func TestBTWaitingMagnetsYieldToHTTPAndResumeWithinLimit(t *testing.T) {
	for _, n := range []int{6, 15} {
		t.Run(fmt.Sprint(n), func(t *testing.T) { checkMagnetQueue(t, n) })
	}
}

func checkMagnetQueue(t *testing.T, count int) {
	m := &discoveryManager{pending: make(chan *discoveryFetcher, 8)}
	d := NewDownloader(&DownloaderConfig{Storage: NewMemStorage(), StorageDir: t.TempDir(), FetchManagers: []fetcher.FetcherManager{m, &httpProtocol.FetcherManager{}}})
	if err := d.Setup(); err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	d.cfg.MaxRunning = 5
	var fs []*discoveryFetcher
	var ids []string
	for i := 0; i < count; i++ {
		id, err := d.CreateDirect(&base.Request{Protocol: "bt", URL: fmt.Sprintf("magnet:?xt=urn:btih:%040x", i+1)}, &base.Options{Path: t.TempDir()})
		if err != nil {
			t.Fatal(err)
		}
		f := <-m.pending
		fs = append(fs, f)
		ids = append(ids, id)
		select {
		case <-f.entered:
		case <-time.After(2 * time.Second):
			t.Fatalf("magnet %d never reached discovery", i+1)
		}
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte("ok")) }))
	defer srv.Close()
	id, err := d.CreateDirect(&base.Request{Protocol: "http", URL: srv.URL + "/sample.txt"}, &base.Options{Path: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	waitStatus(t, d, id, base.DownloadStatusDone, 3*time.Second)
	for _, f := range fs {
		close(f.ready)
	}
	started := func() int {
		n := 0
		for _, f := range fs {
			if f.started.Load() {
				n++
			}
		}
		return n
	}
	deadline := time.Now().Add(3 * time.Second)
	for started() < 5 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	time.Sleep(100 * time.Millisecond)
	if n := started(); n != 5 {
		t.Fatalf("expected 5 active transfers, got %d", n)
	}
	for i, f := range fs {
		if f.started.Load() {
			if err := d.Pause(&TaskFilter{IDs: []string{ids[i]}}); err != nil {
				t.Fatal(err)
			}
			break
		}
	}
	deadline = time.Now().Add(2 * time.Second)
	for started() < 6 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if started() != 6 {
		t.Fatal("last ready torrent never resumed")
	}
}
