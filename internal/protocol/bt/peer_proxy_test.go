package bt_test

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/internal/protocol/bt"
	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/GopeedLab/gopeed/pkg/download"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
	socks5 "github.com/armon/go-socks5"
)

func relayPeerConnect(w http.ResponseWriter, r *http.Request, expected, backend string, connects *atomic.Int32) {
	if r.Host != expected {
		http.Error(w, "unexpected peer", http.StatusBadGateway)
		return
	}
	upstream, err := net.DialTimeout("tcp", backend, time.Second)
	if err != nil {
		http.Error(w, "peer unavailable", http.StatusBadGateway)
		return
	}
	defer upstream.Close()
	conn, rw, err := w.(http.Hijacker).Hijack()
	if err != nil {
		return
	}
	defer conn.Close()
	if _, err := io.WriteString(rw, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
		return
	}
	if err := rw.Flush(); err != nil {
		return
	}
	connects.Add(1)
	go func() {
		_, _ = io.Copy(upstream, rw)
		_ = upstream.Close()
	}()
	_, _ = io.Copy(conn, upstream)
}

func TestMagnetPeerUsesTaskSOCKSProxy(t *testing.T) {
	bt.UseLoopbackClients(t, 5*time.Second)
	seedDir := t.TempDir()
	const name = "proxied-peer.bin"
	payload := bytes.Repeat([]byte("kownload peer transfer\n"), 256)
	if err := os.WriteFile(filepath.Join(seedDir, name), payload, 0o600); err != nil {
		t.Fatal(err)
	}
	info := metainfo.Info{PieceLength: 16 << 10}
	if err := info.BuildFromFilePath(filepath.Join(seedDir, name)); err != nil {
		t.Fatal(err)
	}
	infoBytes, err := bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	mi := &metainfo.MetaInfo{InfoBytes: infoBytes}
	_, seeder := newSeeder(t, seedDir, mi)
	backend := fmt.Sprintf("127.0.0.1:%d", seeder.LocalPort())

	// The advertised endpoint can only reach the seeder through the proxy.
	// It also counts any mistakenly attempted direct TCP connections.
	trap, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = trap.Close() })
	var direct, proxied atomic.Int32
	go func() {
		for {
			conn, err := trap.Accept()
			if err != nil {
				return
			}
			direct.Add(1)
			_ = conn.Close()
		}
	}()
	advertised := trap.Addr().String()

	server, err := socks5.New(&socks5.Config{
		Credentials: socks5.StaticCredentials{"client": "secret"},
		Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
			if address != advertised {
				return nil, fmt.Errorf("unexpected SOCKS destination %s", address)
			}
			proxied.Add(1)
			return (&net.Dialer{}).DialContext(ctx, network, backend)
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = listener.Close() })
	go func() { _ = server.Serve(listener) }()

	downloader := download.NewDownloader(&download.DownloaderConfig{
		StorageDir:    t.TempDir(),
		FetchManagers: []fetcher.FetcherManager{new(bt.FetcherManager)},
	})
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = downloader.Close() })
	dir := t.TempDir()
	result, err := downloader.Resolve(&base.Request{
		URL: mi.Magnet(nil, &info).String() + "&x.pe=" + url.QueryEscape(advertised),
		Proxy: &base.RequestProxy{
			Mode: base.RequestProxyModeCustom, Scheme: "socks5", Host: listener.Addr().String(),
			Usr: "client", Pwd: "secret",
		},
	}, &base.Options{Path: dir})
	if err != nil {
		t.Fatalf("metadata through SOCKS5 peer: %v", err)
	}
	id, err := downloader.Create(result.ID)
	if err != nil {
		t.Fatal(err)
	}
	waitStatus(t, downloader, id, base.DownloadStatusDone, 8*time.Second)
	got, err := os.ReadFile(filepath.Join(dir, name))
	if err != nil || !bytes.Equal(got, payload) {
		t.Fatalf("payload through SOCKS5 peer doesn't match: %v", err)
	}
	if proxied.Load() == 0 || direct.Load() != 0 {
		t.Fatalf("peer path counts: proxied %d, direct %d", proxied.Load(), direct.Load())
	}
}
