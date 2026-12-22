package bt_test

import (
	"bytes"
	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/internal/protocol/bt"
	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/GopeedLab/gopeed/pkg/download"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestSupplementOriginalTaskNoSecondDownload(t *testing.T) {
	bt.UseLoopbackClients(t, resolveDeadline)
	src, out := t.TempDir(), t.TempDir()
	payload := bytes.Repeat([]byte("late seed"), 32000)
	name := "supplement.bin"
	file := filepath.Join(src, name)
	if err := os.WriteFile(file, payload, 0600); err != nil {
		t.Fatal(err)
	}
	info := metainfo.Info{PieceLength: 64 << 10}
	if err := info.BuildFromFilePath(file); err != nil {
		t.Fatal(err)
	}
	raw, err := bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	mi := &metainfo.MetaInfo{InfoBytes: raw}
	var body bytes.Buffer
	if err = mi.Write(&body); err != nil {
		t.Fatal(err)
	}
	d := download.NewDownloader(&download.DownloaderConfig{StorageDir: t.TempDir(), Storage: download.NewMemStorage(), FetchManagers: []fetcher.FetcherManager{new(bt.FetcherManager)}})
	if err = d.Setup(); err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	uri := mi.Magnet(nil, nil).String()
	id := createMagnet(t, d, uri, out)
	waitTorrents(t, 1)
	wrong := bytes.Replace(body.Bytes(), []byte(name), []byte("supplement.bon"), 1)
	if d.SupplyBTMetadata(id, wrong) == nil {
		t.Fatal("wrong file accepted")
	}
	if err = d.Pause(&download.TaskFilter{IDs: []string{id}}); err != nil {
		t.Fatal(err)
	}
	if d.SupplyBTMetadata(id, body.Bytes()) == nil {
		t.Fatal("resumed after explicit pause")
	}
	waitTorrents(t, 0)
	if err = d.Continue(&download.TaskFilter{IDs: []string{id}}); err != nil {
		t.Fatal(err)
	}
	waitTorrents(t, 1)
	if err = d.SupplyBTMetadata(id, body.Bytes()); err != nil {
		t.Fatal(err)
	}
	seed, _ := newSeeder(t, src, mi)
	seed.AddClientPeer(bt.SharedClient())
	waitStatus(t, d, id, base.DownloadStatusDone, 7*time.Second)
	got, err := os.ReadFile(filepath.Join(out, name))
	if err != nil || !bytes.Equal(got, payload) || len(d.GetTasks()) != 1 || d.GetTask(id).Meta.Req.URL != uri {
		t.Fatalf("wrong output or extra task: %v", err)
	}
}
