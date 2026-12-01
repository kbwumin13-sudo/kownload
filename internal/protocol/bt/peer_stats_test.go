package bt

import (
	"context"
	"io"
	"net"
	"sync/atomic"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/bt"
	"github.com/anacrolix/torrent"
)

func startPeerDiagnosticTask(t *testing.T, magnet string, proxy *base.RequestProxy) (*Fetcher, *torrent.Torrent) {
	t.Helper()
	f := buildFetcher().(*Fetcher)
	f.config.Trackers = nil
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		done <- f.ResolveTask(ctx, &base.Request{URL: magnet, Proxy: proxy}, &base.Options{})
	}()
	t.Cleanup(func() {
		cancel()
		_ = waitResolve(t, done)
		_ = f.Close()
	})
	var tr *torrent.Torrent
	waitUntil(t, "task owns its native torrent", func() bool {
		f.opMu.Lock()
		defer f.opMu.Unlock()
		tr = f.heldTorrent
		return tr != nil
	})
	return f, tr
}

func diagnosticPeer(t *testing.T, onConn func(net.Conn)) net.Listener {
	t.Helper()
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				_ = c.SetDeadline(time.Now().Add(3 * time.Second))
				onConn(c)
			}()
		}
	}()
	return l
}

func TestObservedPeerFailuresFollowNativeOutboundHandshake(t *testing.T) {
	UseLoopbackClients(t, time.Second)
	var accepted atomic.Int32
	baseConfig := configureClient
	configureClient = func(cfg *torrent.ClientConfig) {
		baseConfig(cfg)
		cfg.HeaderObfuscationPolicy = torrent.HeaderObfuscationPolicy{RequirePreferred: true}
		cfg.Callbacks.PeerConnAdded = append(cfg.Callbacks.PeerConnAdded, func(*torrent.PeerConn) { accepted.Add(1) })
		cfg.HandshakesTimeout = 150 * time.Millisecond
	}
	f, tr := startPeerDiagnosticTask(t, offlineMagnet, &base.RequestProxy{Mode: base.RequestProxyModeNone})
	stats := func() *model.PeerAttempts { return f.Stats().(*model.Stats).PeerAttempts }
	add := func(l net.Listener) { tr.AddPeers([]torrent.PeerInfo{{Addr: l.Addr(), Trusted: true}}) }

	healthy := diagnosticPeer(t, func(c net.Conn) {
		var msg [68]byte
		if _, err := io.ReadFull(c, msg[:]); err == nil {
			copy(msg[48:], "different peer id...")
			_, _ = c.Write(msg[:])
		}
	})
	add(healthy)
	waitUntil(t, "valid handshake accepted and then disconnected", func() bool {
		return accepted.Load() > 0 && f.Stats().(*model.Stats).ActivePeers == 0
	})
	if got := stats(); got.HandshakeFailed != 0 || got.DialFailed != 0 || got.Limited {
		t.Fatalf("post-handshake disconnect counted: %+v", got)
	}

	closed := diagnosticPeer(t, func(c net.Conn) { _, _ = io.CopyN(io.Discard, c, 68) })
	add(closed)
	waitUntil(t, "peer closes before replying", func() bool { return stats().HandshakeFailed == 1 })
	if got := stats(); got.LastHandshakeFailure != "closed" || got.DialFailed != 0 {
		t.Fatalf("wrong closed-peer diagnostics: %+v", got)
	}

	slow := diagnosticPeer(t, func(c net.Conn) { _, _ = io.Copy(io.Discard, c) })
	add(slow)
	waitUntil(t, "native handshake deadline expires", func() bool { return stats().HandshakeFailed == 2 })
	if got := stats(); got.LastHandshakeFailure != "timeout" {
		t.Fatalf("wrong timeout diagnostics: %+v", got)
	}

	refused := diagnosticPeer(t, func(net.Conn) {})
	_ = refused.Close()
	add(refused)
	waitUntil(t, "TCP refuses the dial", func() bool { return stats().DialFailed == 1 })
	if got := stats(); got.LastDialFailure != "refused" || got.HandshakeFailed != 2 {
		t.Fatalf("wrong refused-dial diagnostics: %+v", got)
	}
}

func TestObservedPeerFailuresNeverCrossTasks(t *testing.T) {
	UseLoopbackClients(t, time.Second)
	baseConfig := configureClient
	configureClient = func(cfg *torrent.ClientConfig) {
		baseConfig(cfg)
		cfg.HeaderObfuscationPolicy = torrent.HeaderObfuscationPolicy{RequirePreferred: true}
	}
	first, a := startPeerDiagnosticTask(t, offlineMagnet, nil)
	started := make(chan struct{}, 2)
	release := make(chan struct{})
	t.Cleanup(func() { close(release) })
	l := diagnosticPeer(t, func(c net.Conn) {
		if _, err := io.CopyN(io.Discard, c, 68); err == nil {
			started <- struct{}{}
			<-release
		}
	})
	add := func(tr *torrent.Torrent) {
		tr.AddPeers([]torrent.PeerInfo{{Addr: l.Addr(), Trusted: true}})
		select {
		case <-started:
		case <-time.After(2 * time.Second):
			t.Fatal("peer did not receive the handshake")
		}
	}
	add(a)
	second, b := startPeerDiagnosticTask(t, offlineMagnet[:len(offlineMagnet)-1]+"1", nil)
	add(b) // Same endpoint, two different torrents.
	release <- struct{}{}
	release <- struct{}{}
	waitUntil(t, "both real dials have ended", func() bool {
		return a.Stats().HalfOpenPeers == 0 && b.Stats().HalfOpenPeers == 0
	})
	p := first.Stats().(*model.Stats).PeerAttempts
	q := second.Stats().(*model.Stats).PeerAttempts
	if !p.Limited || !q.Limited || p.HandshakeFailed != 1 || q.HandshakeFailed != 0 || p.LastHandshakeFailure != "closed" {
		t.Fatalf("misattributed shared endpoint: first=%+v second=%+v", p, q)
	}
	if err := second.Close(); err != nil {
		t.Fatal(err)
	}
	// The remaining task must not inherit any late dials from the departed task.
	l = diagnosticPeer(t, func(c net.Conn) {
		_, _ = io.CopyN(io.Discard, c, 68)
		started <- struct{}{}
	})
	add(a)
	waitUntil(t, "remaining task's dial ends", func() bool { return a.Stats().HalfOpenPeers == 0 })
	if got := first.Stats().(*model.Stats).PeerAttempts; !got.Limited || got.HandshakeFailed != 1 {
		t.Fatalf("ambiguous client resumed counting: %+v", got)
	}
}
