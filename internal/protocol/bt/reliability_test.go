package bt_test

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/internal/protocol/bt"
	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/GopeedLab/gopeed/pkg/download"
	protocol "github.com/GopeedLab/gopeed/pkg/protocol/bt"
	"github.com/anacrolix/torrent/metainfo"
	"github.com/anacrolix/torrent/tracker"
)

func TestBTTrackerFailureClassification(t *testing.T) {
	for _, tc := range []struct {
		name       string
		respond    bool
		wantAnswer bool
	}{
		{name: "tracker-reachable-swarm-empty", respond: true, wantAnswer: true},
		{name: "tracker-connection-interrupted"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			bt.UseLoopbackClients(t, 2*time.Second, true)
			var announcements, answers atomic.Int32
			trackerServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if len(r.URL.Query().Get("info_hash")) != 20 || r.URL.Path != "/announce" {
					http.Error(w, "unexpected announce", http.StatusBadRequest)
					return
				}
				announcements.Add(1)
				if tc.respond {
					_, err := w.Write([]byte("d8:intervali120e5:peers0:e"))
					if err == nil {
						answers.Add(1)
					}
					return
				}
				panic(http.ErrAbortHandler) // Close the TCP stream before sending headers.
			}))
			defer trackerServer.Close()
			trackerURL := trackerServer.URL + "/announce"
			// An unwrapped Tracker client sees whether the discovery transport
			// worked. The same magnet symptom cannot by itself establish that.
			ctx, cancel := context.WithTimeout(context.Background(), time.Second)
			defer cancel()
			answer, err := (tracker.Announce{TrackerUrl: trackerURL, Context: ctx}).Do()
			if tc.wantAnswer != (err == nil) || len(answer.Peers) != 0 {
				t.Fatalf("tracker got %d peers, error %v, expected reachable=%t", len(answer.Peers), err, tc.wantAnswer)
			}
			before := announcements.Load()
			d := download.NewDownloader(&download.DownloaderConfig{
				StorageDir:    t.TempDir(),
				FetchManagers: []fetcher.FetcherManager{new(bt.FetcherManager)},
			})
			if err := d.Setup(); err != nil {
				t.Fatal(err)
			}
			defer d.Close()
			magnet := "magnet:?xt=urn:btih:" + strings.Repeat("61", 20) + "&tr=" + url.QueryEscape(trackerURL)
			path := t.TempDir()
			if _, err := d.Resolve(&base.Request{URL: magnet}, &base.Options{Path: path}); !errors.Is(err, context.DeadlineExceeded) {
				t.Fatalf("interactive preview should wait for unavailable metadata, got %v", err)
			}
			if announcements.Load() <= before || tc.wantAnswer != (answers.Load() > 0) {
				t.Fatalf("unexpected announce trace, attempts=%d responses=%d", announcements.Load(), answers.Load())
			}
			id := createMagnet(t, d, magnet, path)
			waitTorrents(t, 1)
			task := d.GetTask(id)
			if task.Meta.Res != nil || task.Progress.Downloaded != 0 || task.Status != base.DownloadStatusRunning {
				t.Fatalf("unexpected task state before metadata, status=%s downloaded=%d", task.Status, task.Progress.Downloaded)
			}
			stats, err := d.Stats(id)
			if err != nil {
				t.Fatal(err)
			}
			btStats := stats.(*protocol.Stats)
			if btStats.TotalPeers != 0 || btStats.MetadataReady || btStats.TotalPieces != nil || btStats.AvailablePieces != nil {
				t.Fatalf("expected no peers, got %+v (%v)", stats, err)
			}
			deadline := time.Now().Add(3 * time.Second)
			for {
				raw, err := d.Stats(id)
				if err != nil {
					t.Fatal(err)
				}
				a := raw.(*protocol.Stats).TrackerAnnounces
				if a != nil && a.Succeeded+a.Failed > 0 {
					if tc.wantAnswer != (a.Succeeded > 0) || (!tc.wantAnswer && a.LastFailure != "closed") {
						t.Fatalf("unexpected tracker diagnostics: %+v", a)
					}
					break
				}
				if time.Now().After(deadline) {
					t.Fatal("live task saw no native announce result")
				}
				time.Sleep(10 * time.Millisecond)
			}
			t.Logf("tracker attempts=%d responses=%d, no metadata or payload", announcements.Load(), answers.Load())
		})
	}
}

func TestBTDiscardPreviewThenResolveSameMagnet(t *testing.T) {
	bt.UseLoopbackClients(t, 3*time.Second)
	m, err := metainfo.LoadFromFile("testdata/test.torrent")
	if err != nil {
		t.Fatal(err)
	}
	info, err := m.UnmarshalInfo()
	if err != nil {
		t.Fatal(err)
	}
	var metadata bytes.Buffer
	if err := m.Write(&metadata); err != nil {
		t.Fatal(err)
	}
	source := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write(metadata.Bytes())
	}))
	defer source.Close()
	d := download.NewDownloader(&download.DownloaderConfig{
		StorageDir:    t.TempDir(),
		FetchManagers: []fetcher.FetcherManager{new(bt.FetcherManager)},
	})
	if err := d.Setup(); err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	magnet := m.Magnet(nil, &info).String() + "&xs=" + url.QueryEscape(source.URL)
	path := t.TempDir()
	resolve := func() string {
		t.Helper()
		res, err := d.Resolve(&base.Request{URL: magnet}, &base.Options{Path: path})
		if err != nil || res.Res.Hash != m.HashInfoBytes().HexString() {
			t.Fatalf("failed to resolve magnet: %v", err)
		}
		return res.ID
	}
	first := resolve()
	waitTorrents(t, 1)
	if err := d.DiscardResolve(first); err != nil {
		t.Fatal(err)
	}
	waitTorrents(t, 0)
	if _, err := d.Create(first); err == nil {
		t.Fatal("a discarded preview could still create a task")
	}
	second := resolve()
	id, err := d.Create(second)
	if err != nil {
		t.Fatal(err)
	}
	if err := d.DiscardResolve(second); err != nil {
		t.Fatal(err)
	}
	waitStatus(t, d, id, base.DownloadStatusRunning, time.Second)
	waitTorrents(t, 1)
}
