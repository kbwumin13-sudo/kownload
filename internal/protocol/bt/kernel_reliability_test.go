package bt

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/anacrolix/torrent"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/merkle"
	"github.com/anacrolix/torrent/metainfo"
)

const (
	pureV2Directory = "pure-v2"
	pureV2Filename  = "payload.bin"
)

func pureV2Fixture(t *testing.T) (*metainfo.MetaInfo, metainfo.MagnetV2, []byte) {
	t.Helper()
	const pieceLength = 16 << 10
	payload := append(bytes.Repeat([]byte("a"), pieceLength), bytes.Repeat([]byte("b"), pieceLength)...)
	pieces := [][sha256.Size]byte{sha256.Sum256(payload[:pieceLength]), sha256.Sum256(payload[pieceLength:])}
	root := merkle.Root(pieces)
	info := metainfo.Info{
		Name:        pureV2Directory,
		MetaVersion: 2,
		PieceLength: pieceLength,
		FileTree: metainfo.FileTree{Dir: map[string]metainfo.FileTree{
			pureV2Filename: {File: metainfo.FileTreeFile{Length: int64(len(payload)), PiecesRoot: string(root[:])}},
		}},
	}
	encoded, err := bencode.Marshal(&info)
	if err != nil {
		t.Fatal(err)
	}
	layer := append(pieces[0][:len(pieces[0]):len(pieces[0])], pieces[1][:]...)
	meta := &metainfo.MetaInfo{
		InfoBytes:   encoded,
		PieceLayers: map[string]string{string(root[:]): string(layer)},
	}
	magnet, err := meta.MagnetV2()
	if err != nil || magnet.InfoHash.Ok || !magnet.V2InfoHash.Ok {
		t.Fatalf("fixture is not pure v2: %v", err)
	}
	return meta, magnet, payload
}

func newPureV2LoopbackClient(t *testing.T, dir string, seed bool) *torrent.Client {
	t.Helper()
	cfg := torrent.NewDefaultClientConfig()
	LoopbackConfig(cfg, dir)
	cfg.Seed = seed
	client, err := torrent.NewClient(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		// Flush each torrent's file checkpoint before closing the default piece database.
		for _, native := range client.Torrents() {
			native.Drop()
		}
		client.Close()
	})
	return client
}

// Exercise the native registration and metadata exchange using a pure v2 hash.
func TestBTKernelPureV2Loopback(t *testing.T) {
	meta, magnet, payload := pureV2Fixture(t)
	hash := magnet.V2InfoHash.Value
	seedDir := t.TempDir()
	seedFile := filepath.Join(seedDir, pureV2Directory, pureV2Filename)
	if err := os.MkdirAll(filepath.Dir(seedFile), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(seedFile, payload, 0o600); err != nil {
		t.Fatal(err)
	}
	seeder := newPureV2LoopbackClient(t, seedDir, true)
	leecher := newPureV2LoopbackClient(t, t.TempDir(), false)
	seederTorrent, err := seeder.AddTorrent(meta)
	if err != nil {
		t.Fatal(err)
	}
	leech, err := leecher.AddMagnet(magnet.String())
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := seederTorrent.VerifyDataContext(ctx); err != nil || seederTorrent.BytesMissing() != 0 {
		t.Fatalf("local seeder cannot verify fixture bytes: %v", err)
	}
	leech.AddClientPeer(seeder)
	select {
	case <-leech.GotInfo():
	case <-ctx.Done():
		t.Fatal("metadata exchange between native clients timed out")
	}
	if got := sha256.Sum256(leech.Metainfo().InfoBytes); got != hash {
		t.Fatal("full v2 metadata hash differs")
	}
	leech.DownloadAll()
	reader := leech.NewReader()
	defer reader.Close()
	reader.SetContext(ctx)
	got, err := io.ReadAll(reader)
	if err != nil || !bytes.Equal(got, payload) {
		t.Fatalf("native peer transfer returned %d of %d expected bytes: %v", len(got), len(payload), err)
	}
}

// Require both public entry points to retain the full v2 identity.
func TestBTKernelPureV2PublicAdd(t *testing.T) {
	meta, magnet, _ := pureV2Fixture(t)
	for _, tc := range []struct {
		name string
		add  func(*torrent.Client) (*torrent.Torrent, error)
	}{
		{"magnet", func(client *torrent.Client) (*torrent.Torrent, error) {
			return client.AddMagnet(magnet.String())
		}},
		{"torrent_file", func(client *torrent.Client) (*torrent.Torrent, error) {
			return client.AddTorrent(meta)
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			client := newPureV2LoopbackClient(t, t.TempDir(), false)
			defer func() {
				if val := recover(); val != nil {
					t.Errorf("native add panicked before discovery: %v", val)
				}
			}()
			added, err := tc.add(client)
			if err != nil {
				t.Fatal(err)
			}
			v2 := magnet.V2InfoHash.Value
			if got := added.InfoHash(); got != *v2.ToShort() {
				t.Fatalf("native short hash = %s, want %s", got, v2.ToShort())
			}
			if err := added.SetInfoBytes(meta.InfoBytes); err != nil {
				t.Fatalf("native registration rejected its matching v2 metadata: %v", err)
			}
			if got := sha256.Sum256(added.Metainfo().InfoBytes); got != v2 {
				t.Fatal("native registration did not retain the full v2 metadata hash")
			}
		})
	}
	t.Run("different_full_hash_with_same_wire_hash", func(t *testing.T) {
		client := newPureV2LoopbackClient(t, t.TempDir(), false)
		wrong := magnet
		hash := wrong.V2InfoHash.Value
		hash[len(hash)-1] ^= 1
		wrong.V2InfoHash.Value = hash
		added, err := client.AddMagnet(wrong.String())
		if err != nil {
			t.Fatal(err)
		}
		if err := added.SetInfoBytes(meta.InfoBytes); err == nil {
			t.Fatal("metadata with the wrong full v2 hash was accepted")
		}
	})
}

func TestBTAdapterDownloadsPureV2(t *testing.T) {
	meta, magnet, payload := pureV2Fixture(t)
	seedDir := t.TempDir()
	seedFile := filepath.Join(seedDir, pureV2Directory, pureV2Filename)
	if err := os.MkdirAll(filepath.Dir(seedFile), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(seedFile, payload, 0o600); err != nil {
		t.Fatal(err)
	}
	seeder := newPureV2LoopbackClient(t, seedDir, true)
	seed, err := seeder.AddTorrent(meta)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := seed.VerifyDataContext(ctx); err != nil || seed.BytesMissing() != 0 {
		t.Fatalf("local seeder cannot verify fixture bytes: %v", err)
	}

	torrentPath := filepath.Join(t.TempDir(), "pure v2 种子.torrent")
	var encoded bytes.Buffer
	if err := meta.Write(&encoded); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(torrentPath, encoded.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}
	fileURL := &url.URL{Scheme: "file", Path: "/" + strings.TrimPrefix(filepath.ToSlash(torrentPath), "/")}
	fullHash := fmt.Sprintf("%x", sha256.Sum256(meta.InfoBytes))
	for _, entry := range []struct{ name, source string }{
		{name: "magnet", source: magnet.String()},
		{name: "torrent_file_url", source: fileURL.String()},
	} {
		t.Run(entry.name, func(t *testing.T) {
			offlineClient(t)
			f := buildFetcher().(*Fetcher)
			defer f.Close()
			downloadDir := t.TempDir()
			done := make(chan error, 1)
			go func() {
				done <- f.ResolveContext(ctx, &base.Request{URL: entry.source}, &base.Options{Path: downloadDir})
			}()
			native := waitTorrentRefs(t, 1)
			if native.AddClientPeer(seeder) == 0 {
				t.Fatal("could not add local v2 seeder")
			}
			if err := waitResolve(t, done); err != nil {
				t.Fatal(err)
			}
			res := f.Meta().Res
			if res.Hash != fullHash || res.Size != int64(len(payload)) ||
				res.Name != pureV2Directory || len(res.Files) != 1 || res.Files[0].Name != pureV2Filename {
				t.Fatalf("incorrect pure v2 resource metadata: %+v", res)
			}
			if err := f.Start(); err != nil {
				t.Fatal(err)
			}
			select {
			case <-native.Complete().On():
			case <-ctx.Done():
				t.Fatalf("v2 payload did not complete, %d bytes missing", native.BytesMissing())
			}
			if complete, err := f.finishLegacyDownload(); err != nil || !complete {
				t.Fatalf("production fetcher did not accept the downloaded file: %v, %v", complete, err)
			}
			actual, err := os.ReadFile(filepath.Join(downloadDir, pureV2Directory, pureV2Filename))
			if err != nil || !bytes.Equal(actual, payload) {
				t.Fatalf("downloaded %d of %d expected bytes: %v", len(actual), len(payload), err)
			}
		})
	}
	t.Run("shared_torrent_rejects_wrong_full_hash", func(t *testing.T) {
		offlineClient(t)
		original := buildFetcher().(*Fetcher)
		defer original.Close()
		if err := original.ResolveContext(ctx, &base.Request{URL: fileURL.String()}, &base.Options{Path: t.TempDir()}); err != nil {
			t.Fatal(err)
		}
		wrong := magnet
		hash := wrong.V2InfoHash.Value
		hash[len(hash)-1] ^= 1
		wrong.V2InfoHash.Value = hash
		other := buildFetcher().(*Fetcher)
		defer other.Close()
		if err := other.ResolveContext(ctx, &base.Request{URL: wrong.String()}, &base.Options{Path: t.TempDir()}); !errors.Is(err, errMismatchedV2InfoHash) {
			t.Fatalf("shared torrent returned the wrong full v2 identity: %v", err)
		}
		if !original.torrentReady.Load() || original.Meta().Res.Hash != fullHash {
			t.Fatal("the valid torrent lost its identity or readiness")
		}
	})
}
