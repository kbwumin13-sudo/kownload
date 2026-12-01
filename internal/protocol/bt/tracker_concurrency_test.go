package bt

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/anacrolix/torrent"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
)

func TestColdEmbeddedTrackerSharesBusySubscriptionWindow(t *testing.T) {
	UseLoopbackClients(t, 45*time.Second, true)
	seedDir := t.TempDir()
	payload := bytes.Repeat([]byte("real seed after busy subscription\n"), 2951)
	path := filepath.Join(seedDir, "payload.bin")
	if err := os.WriteFile(path, payload, 0600); err != nil {
		t.Fatal(err)
	}
	info := metainfo.Info{PieceLength: 16 << 10}
	if err := info.BuildFromFilePath(path); err != nil {
		t.Fatal(err)
	}
	raw, err := bencode.Marshal(&info)
	if err != nil {
		t.Fatal(err)
	}
	meta := &metainfo.MetaInfo{InfoBytes: raw}
	ih := meta.HashInfoBytes()
	seed := newLoopbackTransportClient(t, seedDir, "tcp", true, false)
	st, err := seed.AddTorrent(meta)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Second)
	defer cancel()
	if err := st.VerifyDataContext(ctx); err != nil || st.BytesMissing() != 0 {
		t.Fatalf("bad seed: %v missing %d", err, st.BytesMissing())
	}
	var live, peak atomic.Int32
	count := func() func() {
		n := live.Add(1)
		for old := peak.Load(); n > old && !peak.CompareAndSwap(old, n); old = peak.Load() {
		}
		return func() { live.Add(-1) }
	}
	entered := make(chan struct{}, 600)
	quit := make(chan struct{})
	firstHealthy := make(chan time.Time, 1)
	var secondFallback atomic.Int32
	slow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		finish := count()
		defer finish()
		if r.URL.Query().Get("info_hash") == string(ih[:]) {
			secondFallback.Add(1)
		} else {
			select {
			case entered <- struct{}{}:
			default:
			}
		}
		select {
		case <-quit:
		case <-r.Context().Done():
		}
	}))
	defer slow.Close()
	defer close(quit)
	var once sync.Once
	healthy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		finish := count()
		defer finish()
		if r.URL.Query().Get("info_hash") != string(ih[:]) {
			http.Error(w, "bad hash", 400)
			return
		}
		once.Do(func() { firstHealthy <- time.Now() })
		peers := binary.BigEndian.AppendUint16([]byte{127, 0, 0, 1}, uint16(seed.LocalPort()))
		reply, err := bencode.Marshal(map[string]any{"interval": 1800, "peers": string(peers)})
		if err != nil {
			t.Error(err)
			return
		}
		w.Write(reply)
	}))
	defer healthy.Close()
	var urls []string
	for i := range 543 {
		urls = append(urls, fmt.Sprintf("%s/announce-%03d", slow.URL, i))
	}
	acquire := func(uri string) (*Fetcher, *torrent.Torrent) {
		t.Helper()
		f := buildFetcher().(*Fetcher)
		f.config.Trackers = urls
		f.meta.Opts = &base.Options{Path: t.TempDir()}
		t.Cleanup(func() { f.Close() })
		f.opMu.Lock()
		tor, err := f.acquireLocked(ctx, &base.Request{URL: uri, Proxy: &base.RequestProxy{Mode: base.RequestProxyModeNone}})
		f.opMu.Unlock()
		if err != nil {
			t.Fatal(err)
		}
		return f, tor
	}
	first, _ := acquire(offlineMagnet)
	defer first.Close()
	for range 28 {
		select {
		case <-entered:
		case <-time.After(5 * time.Second):
			t.Fatalf("slow trackers did not fill window, live=%d", live.Load())
		}
	}
	time.Sleep(35 * time.Millisecond)
	before := live.Load()
	magnet := meta.Magnet(nil, &info)
	magnet.Trackers = []string{healthy.URL + "/only-embedded-tracker"}
	start := time.Now()
	f, tor := acquire(magnet.String())
	defer f.Close()
	limit := 3 * time.Second
	if delay := os.Getenv("KOWNLOAD_FIXTURE_WAIT"); delay != "" {
		limit, err = time.ParseDuration(delay)
		if err != nil {
			t.Fatal(err)
		}
	}
	select {
	case when := <-firstHealthy:
		t.Logf("first task slow=%d first embedded announce=%s second slow requests before healthy=%d", before, when.Sub(start), secondFallback.Load())
	case <-time.After(limit):
		t.Fatalf("embedded tracker still waiting after %s, first active=%d second slow attempts=%d", limit, before, secondFallback.Load())
	}
	select {
	case <-tor.GotInfo():
	case <-time.After(3 * time.Second):
		t.Fatal("no metadata from tracker-supplied peer")
	}
	tor.DownloadAll()
	reader := tor.NewReader()
	defer reader.Close()
	reader.SetContext(ctx)
	got, err := io.ReadAll(reader)
	if err != nil || !bytes.Equal(got, payload) {
		t.Fatalf("received %d/%d bytes err=%v", len(got), len(payload), err)
	}
	if peak.Load() > 32 {
		t.Fatalf("peak concurrency %d", peak.Load())
	}
	t.Logf("completed %d bytes, elapsed %s, peak concurrency %d", len(got), time.Since(start), peak.Load())
}
