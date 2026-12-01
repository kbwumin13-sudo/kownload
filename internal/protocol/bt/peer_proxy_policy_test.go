package bt

import (
	"context"
	"crypto/tls"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/net/http/httpproxy"
)

type countingPeerDialer struct {
	network string
	dials   atomic.Int32
}

func (d *countingPeerDialer) DialerNetwork() string { return d.network }

func (d *countingPeerDialer) Dial(context.Context, string) (net.Conn, error) {
	d.dials.Add(1)
	left, right := net.Pipe()
	_ = right.Close()
	return left, nil
}

func TestPeerProxyDialHonorsBypassAndFailure(t *testing.T) {
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodConnect || r.Host != "192.0.2.43:6881" {
			t.Errorf("unexpected request %s %s", r.Method, r.Host)
		}
		requests.Add(1)
		w.WriteHeader(http.StatusProxyAuthRequired)
	}))
	defer server.Close()
	route := (&httpproxy.Config{HTTPProxy: server.URL, NoProxy: "192.0.2.42"}).ProxyFunc()
	policy := func(r *http.Request) (*url.URL, error) { return route(r.URL) }
	tcp := &countingPeerDialer{network: "tcp4"}
	udp := &countingPeerDialer{network: "udp4"}
	observation := new(peerObservation)
	attempts := observation.bind(nil, [20]byte{1})
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()

	for _, native := range []*countingPeerDialer{tcp, udp} {
		dialer := peerProxyDialer{Dialer: native, proxy: policy, observation: observation}
		conn, err := dialer.Dial(ctx, "192.0.2.42:6881")
		if err != nil {
			t.Fatalf("bypassed %s peer: %v", native.network, err)
		}
		_ = conn.Close()
		conn, err = dialer.Dial(ctx, "192.0.2.43:6881")
		if conn != nil {
			_ = conn.Close()
		}
		if err == nil || native.dials.Load() != 1 {
			t.Fatalf("proxy-selected %s peer reached a direct route, err=%v", native.network, err)
		}
	}
	if requests.Load() != 1 {
		t.Fatalf("expected a single TCP CONNECT after the HTTP-only route lookup, got %d", requests.Load())
	}
	if stats := attempts.snapshot(); stats.DialFailed != 1 || stats.LastDialFailure != "proxyAuth" || stats.HandshakeFailed != 0 {
		t.Fatalf("proxy skips or discarded sockets miscounted: %+v", stats)
	}
}

func TestPeerHTTPConnectPreservesBufferedPayload(t *testing.T) {
	const peerAddress = "192.0.2.44:6881"
	const payload = "buffered-bytes-from-the-peer"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodConnect || r.Host != peerAddress || r.Header.Get("Proxy-Authorization") != "Basic dXNlcjpwYXNz" {
			w.WriteHeader(http.StatusProxyAuthRequired)
			return
		}
		conn, rw, err := w.(http.Hijacker).Hijack()
		if err != nil {
			t.Error(err)
			return
		}
		defer conn.Close()
		if _, err := io.WriteString(rw, "HTTP/1.1 200 Connection Established\r\n\r\n"+payload); err != nil {
			t.Error(err)
			return
		}
		if err := rw.Flush(); err != nil {
			t.Error(err)
		}
	}))
	defer server.Close()
	route, err := url.Parse(server.URL)
	if err != nil {
		t.Fatal(err)
	}
	route.User = url.UserPassword("user", "pass")
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	conn, err := dialPeerHTTPProxy(ctx, route, peerAddress)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	got, err := io.ReadAll(conn)
	if err != nil || string(got) != payload {
		t.Fatalf("buffered peer payload = %s, err %v", strconv.Quote(string(got)), err)
	}
}

func TestPeerProxyTLSValidatesCertificate(t *testing.T) {
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
		t.Error("sent CONNECT over an untrusted TLS connection")
	}))
	server.Config.ErrorLog = log.New(io.Discard, "", 0)
	server.StartTLS()
	defer server.Close()

	route, err := url.Parse(server.URL)
	if err != nil {
		t.Fatal(err)
	}
	native := &countingPeerDialer{network: "tcp4"}
	d := peerProxyDialer{Dialer: native, proxy: http.ProxyURL(route)}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	conn, err := d.Dial(ctx, "192.0.2.45:6881")
	if conn != nil {
		_ = conn.Close()
	}
	var verification *tls.CertificateVerificationError
	if !errors.As(err, &verification) || native.dials.Load() != 0 {
		t.Fatalf("unexpected peer TLS policy, dials=%d err=%v", native.dials.Load(), err)
	}
}
