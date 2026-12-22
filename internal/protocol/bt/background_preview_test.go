package bt_test

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/internal/protocol/bt"
	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/GopeedLab/gopeed/pkg/download"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
)

func TestWaitMagnetPreviewNeverStartsPayload(t *testing.T) {
	bt.UseLoopbackClients(t, 60*time.Millisecond)
	dir, out := t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "choose.bin"), make([]byte, 512<<10), 0600); err != nil {
		t.Fatal(err)
	}
	info := metainfo.Info{PieceLength: 64 << 10}
	if err := info.BuildFromFilePath(filepath.Join(dir, "choose.bin")); err != nil {
		t.Fatal(err)
	}
	raw, err := bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	mi := &metainfo.MetaInfo{InfoBytes: raw}
	req := &base.Request{URL: mi.Magnet(nil, &info).String()}
	d := download.NewDownloader(&download.DownloaderConfig{StorageDir: t.TempDir(), FetchManagers: []fetcher.FetcherManager{new(bt.FetcherManager)}})
	if err = d.Setup(); err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	options := &base.Options{Path: out}
	if _, err = d.WaitMagnetPreview(context.Background(), &base.Request{URL: "https://example.invalid/file.torrent"}, options); err == nil {
		t.Fatal("non-magnet accepted")
	}
	if _, err = d.ResolveContext(context.Background(), req, options); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatal(err)
	}
	waitTorrents(t, 0)
	for _, stop := range []bool{true, false} {
		ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
		done := make(chan struct{})
		var result *download.ResolveResult
		go func() { defer close(done); result, err = d.WaitMagnetPreview(ctx, req, options) }()
		waitTorrents(t, 1)
		time.Sleep(180 * time.Millisecond)
		select {
		case <-done:
			cancel()
			t.Fatalf("ended prematurely: %v", err)
		default:
		}
		if stop {
			cancel()
		} else {
			seed, _ := newSeeder(t, dir, mi)
			seed.AddClientPeer(bt.SharedClient())
		}
		select {
		case <-done:
		case <-time.After(10 * time.Second):
			cancel()
			t.Fatal("wait leaked")
		}
		cancel()
		if stop {
			if !errors.Is(err, context.Canceled) {
				t.Fatal(err)
			}
		} else {
			if err != nil || result == nil || result.ID == "" || len(result.Res.Files) != 1 {
				t.Fatalf("invalid preview: %v %v", result, err)
			}
			if err = d.DiscardResolve(result.ID); err != nil {
				t.Fatal(err)
			}
		}
		waitTorrents(t, 0)
		if len(d.GetTasks()) != 0 {
			t.Fatal("preview created a task")
		}
		if _, err := os.Stat(filepath.Join(out, "choose.bin")); !os.IsNotExist(err) {
			t.Fatal("preview wrote payload")
		}
	}
}
