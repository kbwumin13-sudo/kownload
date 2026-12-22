package bt

import (
	"bytes"
	"context"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/anacrolix/torrent"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
)

func localFile(t *testing.T, mi *metainfo.MetaInfo) []byte {
	t.Helper()
	var b bytes.Buffer
	if err := mi.Write(&b); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

func TestSupplementFullV2IdentityAndLayers(t *testing.T) {
	mi, m, _ := pureV2Fixture(t)
	spec, err := torrent.TorrentSpecFromMagnetUri(m.String())
	if err != nil {
		t.Fatal(err)
	}
	if _, err = checkedSupplement(localFile(t, mi), spec); err != nil {
		t.Fatal(err)
	}
	wrong := *spec
	wrong.InfoHashV2.Value[31] ^= 1
	if _, err = checkedSupplement(localFile(t, mi), &wrong); err != errWrongSupplement {
		t.Fatal(err)
	}
	for key := range mi.PieceLayers {
		mi.PieceLayers[key] = "x"
	}
	if _, err = checkedSupplement(localFile(t, mi), spec); err != errInvalidSupplement {
		t.Fatal(err)
	}
}

func TestSupplementRestoresOriginalMagnet(t *testing.T) {
	offlineClient(t)
	yes := true
	info := metainfo.Info{Name: "owned.bin", Length: 100, PieceLength: 16384, Pieces: make([]byte, 20), Private: &yes}
	raw, err := bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	mi := &metainfo.MetaInfo{InfoBytes: raw, Announce: "http://127.0.0.1:1/announce"}
	url := mi.Magnet(nil, nil).String()
	req := &base.Request{URL: url}
	opts := &base.Options{Path: t.TempDir()}
	f := buildFetcher().(*Fetcher)
	defer f.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- f.ResolveTask(ctx, req, opts) }()
	waitUntil(t, "metadata wait", func() bool { return SharedTorrents() == 1 })
	for _, b := range [][]byte{nil, []byte("not a torrent"), make([]byte, MaxSupplementBytes+1)} {
		if f.SupplyMetadata(b) == nil {
			t.Fatal("accepted malformed metadata")
		}
	}
	mi.Announce = "http://127.0.0.1:2/unrelated"
	if f.SupplyMetadata(localFile(t, mi)) == nil {
		t.Fatal("accepted unrelated private tracker")
	}
	mi.Announce = "http://127.0.0.1:1/announce"
	mi.Comment = "never-store-this-comment"
	mi.UrlList = []string{"https://ignored.invalid/never-use"}
	if err = f.SupplyMetadata(localFile(t, mi)); err != nil {
		t.Fatal(err)
	}
	if err = <-done; err != nil {
		t.Fatal(err)
	}
	if f.SupplyMetadata(localFile(t, mi)) == nil {
		t.Fatal("second application accepted")
	}
	if f.Meta().Req.URL != url || len(f.torrent.WebseedPeerConns()) != 0 {
		t.Fatal("request or network scope changed")
	}
	mgr := new(FetcherManager)
	v, err := mgr.Store(f)
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"never-store", "never-use", "announce"} {
		if bytes.Contains(v.(*fetcherData).Supplement, []byte(key)) {
			t.Fatalf("persisted %s", key)
		}
	}
	f.Close()
	_, restore := mgr.Restore()
	resumed := restore(f.Meta(), v).(*Fetcher)
	resumed.Setup(f.ctl)
	defer resumed.Close()
	if err = resumed.PrepareContext(ctx, req, opts); err != nil {
		t.Fatal(err)
	}
	if !resumed.torrentReady.Load() || resumed.torrent.Info().Name != "owned.bin" || resumed.Meta().Req.URL != url {
		t.Fatal("reopen lost identity")
	}
}

func TestMagnetResumeMetadataWithoutPeers(t *testing.T) {
	offlineClient(t)
	info := metainfo.Info{Name: "resume.bin", Length: 100, PieceLength: 16384, Pieces: make([]byte, 20)}
	raw, err := bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	mi := &metainfo.MetaInfo{InfoBytes: raw, Announce: "http://127.0.0.1:1/only-on-request"}
	uri := mi.Magnet(nil, nil).String()
	req := &base.Request{URL: uri}
	opts := &base.Options{Path: t.TempDir()}
	f := buildFetcher().(*Fetcher)
	defer f.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- f.ResolveTask(ctx, req, opts) }()
	waitUntil(t, "waiting magnet", func() bool { return SharedTorrents() == 1 })
	f.opMu.Lock()
	err = f.heldTorrent.SetInfoBytes(raw)
	f.opMu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	if err = <-done; err != nil {
		t.Fatal(err)
	}
	mgr := new(FetcherManager)
	v, err := mgr.Store(f)
	if err != nil {
		t.Fatal(err)
	}
	saved := v.(*fetcherData)
	if len(saved.ResumeMetadata) == 0 || bytes.Contains(saved.ResumeMetadata, []byte("only-on-request")) || len(saved.Supplement) != 0 {
		t.Fatal("cache missing or contains unrelated fields")
	}
	f.Close()
	_, restore := mgr.Restore()
	resumed := restore(f.Meta(), v).(*Fetcher)
	resumed.Setup(f.ctl)
	defer resumed.Close()
	if err = resumed.PrepareContext(ctx, req, opts); err != nil {
		t.Fatal(err)
	}
	if !resumed.torrentReady.Load() || resumed.torrent.Info().Name != "resume.bin" {
		t.Fatal("lost metadata")
	}
	wrong := &torrent.TorrentSpec{}
	if resumeMetadata(saved.ResumeMetadata, wrong) || len(wrong.InfoBytes) > 0 {
		t.Fatal("unrelated identity accepted")
	}
	spec, _ := torrent.TorrentSpecFromMagnetUri(uri)
	if resumeMetadata([]byte("bad"), spec) || resumeMetadata(make([]byte, maxResumeMetadata+1), spec) {
		t.Fatal("bad cache accepted")
	}
}
