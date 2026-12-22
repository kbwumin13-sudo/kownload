package bt_test

import (
	"bytes"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/internal/protocol/bt"
	httpProtocol "github.com/GopeedLab/gopeed/internal/protocol/http"
	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/GopeedLab/gopeed/pkg/download"
	btmodel "github.com/GopeedLab/gopeed/pkg/protocol/bt"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
)

func TestBTKnownIdleYieldAndLateSource(t *testing.T) {
	bt.UseLoopbackClients(t, resolveDeadline)
	out := t.TempDir()
	var dirs []string
	d := download.NewDownloader(&download.DownloaderConfig{StorageDir: t.TempDir(), Storage: download.NewMemStorage(), FetchManagers: []fetcher.FetcherManager{new(bt.FetcherManager), new(httpProtocol.FetcherManager)}})
	if err := d.Setup(); err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	cfg, _ := d.GetConfig()
	c := *cfg
	c.MaxRunning = 5
	if err := d.PutConfig(&c); err != nil {
		t.Fatal(err)
	}
	ids := []string{}
	var metas []*metainfo.MetaInfo
	for i := 0; i < 6; i++ {
		name := fmt.Sprintf("样本 %d.bin", i)
		dirs = append(dirs, t.TempDir())
		path := filepath.Join(dirs[i], name)
		if err := os.WriteFile(path, bytes.Repeat([]byte{byte(i + 1)}, 256<<10), 0600); err != nil {
			t.Fatal(err)
		}
		info := metainfo.Info{PieceLength: 64 << 10}
		if err := info.BuildFromFilePath(path); err != nil {
			t.Fatal(err)
		}
		raw, err := bencode.Marshal(info)
		if err != nil {
			t.Fatal(err)
		}
		mi := &metainfo.MetaInfo{InfoBytes: raw}
		metas = append(metas, mi)
		f, err := os.Create(path + ".TORRENT")
		if err != nil {
			t.Fatal(err)
		}
		if err = mi.Write(f); err != nil {
			t.Fatal(err)
		}
		f.Close()
		id, err := d.CreateDirect(&base.Request{Protocol: "bt", URL: (&url.URL{Scheme: "file", Path: f.Name()}).String()}, &base.Options{Path: out})
		if err != nil {
			t.Fatal(err)
		}
		ids = append(ids, id)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte("from http")) }))
	defer srv.Close()
	httpID, err := d.CreateDirect(&base.Request{URL: srv.URL + "/safe.txt", Protocol: "http"}, &base.Options{Path: out})
	if err != nil {
		t.Fatal(err)
	}
	waitStatus(t, d, ids[5], base.DownloadStatusRunning, 7*time.Second)
	waitTorrents(t, 6)
	seed, _ := newSeeder(t, dirs[5], metas[5])
	seed.AddClientPeer(bt.SharedClient())
	waitStatus(t, d, httpID, base.DownloadStatusDone, 4*time.Second)
	waitStatus(t, d, ids[5], base.DownloadStatusDone, 5*time.Second)
	lateIndex := -1
	for i := 0; i < 5; i++ {
		stats, e := d.Stats(ids[i])
		if e != nil {
			t.Fatal(e)
		}
		if stats.(*btmodel.Stats).IdlePayload {
			lateIndex = i
		}
		if taskStatus(d, ids[i]) != base.DownloadStatusRunning {
			t.Fatalf("idle task %d lost", i)
		}
	}
	if lateIndex < 0 {
		t.Fatal("no suspended idle swarm")
	}
	pausedIndex := (lateIndex + 1) % 5
	if err = d.Pause(&download.TaskFilter{IDs: []string{ids[pausedIndex]}}); err != nil {
		t.Fatal(err)
	}
	late, _ := newSeeder(t, dirs[lateIndex], metas[lateIndex])
	late.AddClientPeer(bt.SharedClient())
	waitStatus(t, d, ids[lateIndex], base.DownloadStatusDone, 7*time.Second)
	for _, i := range []int{lateIndex, 5} {
		name := fmt.Sprintf("样本 %d.bin", i)
		got, e := os.ReadFile(filepath.Join(out, name))
		want, _ := os.ReadFile(filepath.Join(dirs[i], name))
		if e != nil || !bytes.Equal(got, want) {
			t.Fatalf("%d: incorrect payload %v", i, e)
		}
	}
	if taskStatus(d, ids[pausedIndex]) != base.DownloadStatusPause || len(d.GetTasks()) != 7 {
		t.Fatal("pause lost or duplicate tasks")
	}
}
