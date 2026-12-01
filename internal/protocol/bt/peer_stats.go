package bt

import (
	"context"
	"errors"
	"net"
	"net/http"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	model "github.com/GopeedLab/gopeed/pkg/protocol/bt"
	"github.com/anacrolix/torrent/metainfo"
)

// Native dialers receive an address without the torrent. Only dial attempts
// started while this client has had exactly one owner can be attributed. Once
// it is shared, even a departed torrent may still have outstanding dials.
type peerObservation struct {
	bound bool // under the client registry lock
	owner atomic.Pointer[peerCounters]
}

func (o *peerObservation) bind(previous *peerCounters, hash metainfo.Hash) *peerCounters {
	c := previous
	if c == nil || c.observation != o || c.hash != hash {
		c = &peerCounters{observation: o, hash: hash}
	}
	if !o.bound {
		o.bound = true
		o.owner.Store(c)
	} else if o.owner.Load() != c {
		o.owner.Store(nil)
	}
	return c
}

type peerCounters struct {
	observation *peerObservation
	hash        metainfo.Hash
	mu          sync.Mutex
	data        model.PeerAttempts
}

func (c *peerCounters) snapshot() model.PeerAttempts {
	c.mu.Lock()
	defer c.mu.Unlock()
	data := c.data
	data.Limited = c.observation.owner.Load() != c
	return data
}

func (c *peerCounters) dialResult(conn net.Conn, err error) (net.Conn, error) {
	if c == nil {
		return conn, err
	}
	if err != nil {
		if !errors.Is(err, context.Canceled) {
			c.mu.Lock()
			c.data.DialFailed++
			c.data.LastDialFailure = peerFailure(err)
			c.mu.Unlock()
		}
		return conn, err
	}
	if tcp, ok := conn.(*net.TCPConn); ok {
		// Preserve the native dialFromSocket behavior hidden by our wrapper.
		_ = tcp.SetLinger(0)
	}
	return &observedPeerConn{Conn: conn, counters: c}, nil
}

func peerFailure(err error) string {
	var status peerProxyResponseError
	if errors.As(err, &status) {
		if int(status) == http.StatusProxyAuthRequired {
			return "proxyAuth"
		}
		return "proxyRejected"
	}
	if errors.Is(err, syscall.EPIPE) {
		return "closed"
	}
	if errors.Is(err, syscall.ENETUNREACH) || errors.Is(err, syscall.EHOSTUNREACH) {
		return "unreachable"
	}
	return trackerFailure(err)
}

// In ffbaa65d54e7 only the selected outbound socket gets the handshake
// deadline. On success outgoingConnection clears its write deadline. On
// failure doProtocolHandshakeOnDialResult closes it with the deadline set.
// Unused parallel dials never enter that handshake phase.
type observedPeerConn struct {
	net.Conn
	counters    *peerCounters
	mu          sync.Mutex
	handshaking bool
	ioFailure   string
}

func (c *observedPeerConn) SetDeadline(t time.Time) error {
	err := c.Conn.SetDeadline(t)
	if err == nil {
		c.mu.Lock()
		c.handshaking = !t.IsZero()
		c.mu.Unlock()
	}
	return err
}

func (c *observedPeerConn) SetWriteDeadline(t time.Time) error {
	if t.IsZero() {
		c.mu.Lock()
		c.handshaking = false
		c.mu.Unlock()
	}
	return c.Conn.SetWriteDeadline(t)
}

func (c *observedPeerConn) Read(b []byte) (int, error) {
	n, err := c.Conn.Read(b)
	if err != nil {
		c.recordError(err)
	}
	return n, err
}

func (c *observedPeerConn) Write(b []byte) (int, error) {
	n, err := c.Conn.Write(b)
	if err != nil {
		c.recordError(err)
	}
	return n, err
}

func (c *observedPeerConn) recordError(err error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.handshaking && c.ioFailure == "" {
		c.ioFailure = peerFailure(err)
	}
}

func (c *observedPeerConn) Close() error {
	c.mu.Lock()
	if c.handshaking {
		c.handshaking = false
		reason := c.ioFailure
		if reason == "" {
			reason = "other"
		}
		c.counters.mu.Lock()
		c.counters.data.HandshakeFailed++
		c.counters.data.LastHandshakeFailure = reason
		c.counters.mu.Unlock()
	}
	c.mu.Unlock()
	return c.Conn.Close()
}
