package bt_test

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/binary"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/internal/protocol/bt"
	"github.com/GopeedLab/gopeed/internal/transfer"
	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/GopeedLab/gopeed/pkg/download"
	protocol "github.com/GopeedLab/gopeed/pkg/protocol/bt"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
)

func TestMagnetFollowsUpdatedProxyWithExistingTorrent(t *testing.T) {
	bt.UseLoopbackClients(t, 5*time.Second, true)
	d := download.NewDownloader(&download.DownloaderConfig{
		StorageDir:    t.TempDir(),
		FetchManagers: []fetcher.FetcherManager{new(bt.FetcherManager)},
	})
	if err := d.Setup(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = d.Close() })
	downloadDir := t.TempDir()
	id := createMagnet(t, d, "magnet:?xt=urn:btih:"+strings.Repeat("ab", 20), downloadDir)
	waitTorrents(t, 1)

	seedDir := t.TempDir()
	const name = "tracker-seed.bin"
	payload := make([]byte, 64<<10)
	if _, err := rand.Read(payload); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(seedDir, name), payload, 0o600); err != nil {
		t.Fatal(err)
	}
	info := metainfo.Info{PieceLength: 64 << 10}
	if err := info.BuildFromFilePath(filepath.Join(seedDir, name)); err != nil {
		t.Fatal(err)
	}
	infoBytes, err := bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	const tracker = "http://tracker.invalid/announce"
	mi := &metainfo.MetaInfo{InfoBytes: infoBytes, Announce: tracker}
	_, seed := newSeeder(t, seedDir, mi)
	peer := binary.BigEndian.AppendUint16([]byte{127, 0, 0, 1}, uint16(seed.LocalPort()))
	response, err := bencode.Marshal(map[string]any{"interval": 120, "peers": string(peer)})
	if err != nil {
		t.Fatal(err)
	}
	var announces, connects atomic.Int32
	endpoint := fmt.Sprintf("127.0.0.1:%d", seed.LocalPort())
	infoHash := mi.HashInfoBytes()
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodConnect {
			relayPeerConnect(w, r, endpoint, endpoint, &connects)
			return
		}
		if r.URL.Scheme != "http" || r.URL.Host != "tracker.invalid" || r.URL.Path != "/announce" || r.URL.Query().Get("info_hash") != string(infoHash[:]) {
			http.Error(w, "unexpected tracker request", http.StatusBadRequest)
			return
		}
		announces.Add(1)
		_, _ = w.Write(response)
	}))
	t.Cleanup(proxy.Close)
	current, err := d.GetConfig()
	if err != nil {
		t.Fatal(err)
	}
	updated := *current
	updated.Proxy = &base.DownloaderProxyConfig{Enable: true, Scheme: "http", Host: strings.TrimPrefix(proxy.URL, "http://")}
	if err := d.PutConfig(&updated); err != nil {
		t.Fatal(err)
	}

	magnet := mi.Magnet(nil, &info).String()
	result, err := d.Resolve(&base.Request{URL: magnet}, &base.Options{Path: downloadDir})
	if err != nil {
		t.Fatalf("new magnet missed the updated tracker route: %v", err)
	}
	if announces.Load() == 0 || connects.Load() == 0 || result.Res.Size != int64(len(payload)) {
		t.Fatal("magnet did not retrieve the expected metadata through the proxy tracker")
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	if _, err := d.ResolveContext(ctx, &base.Request{URL: magnet, Proxy: &base.RequestProxy{Mode: base.RequestProxyModeNone}}, &base.Options{Path: t.TempDir()}); !errors.Is(err, transfer.ErrLayoutStorageHeld) {
		t.Fatalf("same infohash should not gain another writer under a different route: %v", err)
	}

	downloadID, err := d.Create(result.ID)
	if err != nil {
		t.Fatal(err)
	}
	deadline := time.After(15 * time.Second)
	ticker := time.NewTicker(50 * time.Millisecond)
	defer ticker.Stop()
	for taskStatus(d, downloadID) != base.DownloadStatusDone {
		select {
		case <-deadline:
			task := d.GetTask(downloadID)
			stats, _ := d.Stats(downloadID)
			t.Fatalf("tracker-seeded download stayed %s with %d bytes and stats %+v", task.Status, task.Progress.Downloaded, stats)
		case <-ticker.C:
		}
	}
	got, err := os.ReadFile(filepath.Join(downloadDir, name))
	if err != nil || !bytes.Equal(got, payload) {
		t.Fatalf("payload does not match the seeder: %v", err)
	}
	transferStats, err := d.Stats(downloadID)
	if err != nil {
		t.Fatal(err)
	}
	pieceStats := transferStats.(*protocol.Stats)
	if !pieceStats.MetadataReady || pieceStats.TotalPieces == nil || *pieceStats.TotalPieces != 1 || pieceStats.VerifiedPieces == nil || *pieceStats.VerifiedPieces != 1 {
		t.Fatalf("completed torrent did not report its verified piece: %+v", pieceStats)
	}
	if taskStatus(d, id) != base.DownloadStatusRunning {
		t.Fatal("the existing task was interrupted by the proxy change")
	}

	info.Name = "custom-proxy.bin"
	infoBytes, err = bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	customInfo := &metainfo.MetaInfo{InfoBytes: infoBytes}
	var source bytes.Buffer
	if err := customInfo.Write(&source); err != nil {
		t.Fatal(err)
	}
	customProxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.String() != "http://custom.invalid/source.torrent" {
			http.Error(w, "unexpected metadata request", http.StatusBadRequest)
			return
		}
		_, _ = w.Write(source.Bytes())
	}))
	t.Cleanup(customProxy.Close)
	customResult, err := d.Resolve(&base.Request{
		URL:   customInfo.Magnet(nil, &info).String() + "&xs=" + url.QueryEscape("http://custom.invalid/source.torrent"),
		Proxy: &base.RequestProxy{Mode: base.RequestProxyModeCustom, Scheme: "http", Host: strings.TrimPrefix(customProxy.URL, "http://")},
	}, &base.Options{Path: t.TempDir()})
	if err != nil || customResult.Res.Hash != customInfo.HashInfoBytes().HexString() {
		t.Fatalf("torrent did not use its own metadata proxy: %v", err)
	}
}
