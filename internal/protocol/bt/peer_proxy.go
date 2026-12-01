package bt

import (
	"bufio"
	"context"
	"crypto/tls"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"time"

	"github.com/anacrolix/torrent"
	"golang.org/x/net/proxy"
)

type peerProxyDialer struct {
	torrent.Dialer
	proxy          func(*http.Request) (*url.URL, error)
	proxyHostnames bool
	observation    *peerObservation
}

type peerProxyResponseError int

func (s peerProxyResponseError) Error() string {
	return fmt.Sprintf("BT peer proxy CONNECT returned HTTP %d", s)
}

func (d peerProxyDialer) Dial(ctx context.Context, address string) (net.Conn, error) {
	var owner *peerCounters
	if d.observation != nil {
		owner = d.observation.owner.Load()
	}
	finishDial := func(conn net.Conn, err error) (net.Conn, error) {
		if err != nil && errors.Is(ctx.Err(), context.Canceled) {
			// The native dial pool cancels competing transports once it is done.
			return conn, err
		}
		return owner.dialResult(conn, err)
	}
	host, _, err := net.SplitHostPort(address)
	if err != nil {
		return nil, err
	}
	network := d.DialerNetwork()
	ip, ipErr := netip.ParseAddr(host)
	if ipErr == nil {
		v4 := ip.Unmap().Is4()
		if (strings.HasSuffix(network, "4") && !v4) || (strings.HasSuffix(network, "6") && v4) {
			return nil, errors.New("BT peer address family does not match dialer")
		}
	}
	if d.proxy == nil {
		return finishDial(d.Dialer.Dial(ctx, address))
	}

	// Raw BT TCP has no URL scheme. Use the secure-web route where present
	// and consult the plain-web route for system setups that configure only HTTP.
	req := (&http.Request{Method: http.MethodConnect, URL: &url.URL{Scheme: "https", Host: address}, Host: address}).WithContext(ctx)
	route, err := d.proxy(req)
	if err == nil && route == nil {
		req.URL.Scheme = "http"
		route, err = d.proxy(req)
	}
	if err != nil {
		return nil, err
	}
	if route == nil {
		return finishDial(d.Dialer.Dial(ctx, address))
	}
	if !strings.HasPrefix(network, "tcp") {
		return nil, errors.New("BT peer requires a TCP proxy route")
	}
	if ipErr != nil && !d.proxyHostnames {
		return nil, errors.New("BT peer hostname already has a TCP proxy dialer")
	}
	if route.Hostname() == "" {
		return nil, errors.New("BT peer proxy has no host")
	}
	switch route.Scheme {
	case "socks5", "socks5h":
		dialer, err := proxy.FromURL(route, proxy.Direct)
		if err != nil {
			return nil, err
		}
		return finishDial(dialer.(proxy.ContextDialer).DialContext(ctx, "tcp", address))
	case "", "http", "https":
		return finishDial(dialPeerHTTPProxy(ctx, route, address))
	default:
		return nil, errors.New("unsupported BT peer proxy scheme")
	}
}

func dialPeerHTTPProxy(ctx context.Context, route *url.URL, address string) (_ net.Conn, err error) {
	port := route.Port()
	if port == "" {
		port = "80"
		if route.Scheme == "https" {
			port = "443"
		}
	}
	var dialer net.Dialer
	raw, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(route.Hostname(), port))
	if err != nil {
		return nil, err
	}
	defer func() {
		if err != nil {
			_ = raw.Close()
		}
	}()
	if deadline, ok := ctx.Deadline(); ok {
		if err := raw.SetDeadline(deadline); err != nil {
			return nil, err
		}
	}
	stop := context.AfterFunc(ctx, func() { _ = raw.SetDeadline(time.Now()) })
	defer stop()

	var conn net.Conn = raw
	if route.Scheme == "https" {
		conn = tls.Client(raw, &tls.Config{ServerName: route.Hostname(), MinVersion: tls.VersionTLS12})
	}
	req := &http.Request{
		Method: http.MethodConnect,
		URL:    &url.URL{Opaque: address},
		Host:   address,
		Header: make(http.Header),
	}
	if route.User != nil {
		password, _ := route.User.Password()
		token := base64.StdEncoding.EncodeToString([]byte(route.User.Username() + ":" + password))
		req.Header.Set("Proxy-Authorization", "Basic "+token)
	}
	if err := req.Write(conn); err != nil {
		return nil, err
	}
	limited := &io.LimitedReader{R: conn, N: 64 << 10}
	reader := bufio.NewReader(limited)
	resp, err := http.ReadResponse(reader, req)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, peerProxyResponseError(resp.StatusCode)
	}
	if !stop() {
		return nil, ctx.Err()
	}
	if err := raw.SetDeadline(time.Time{}); err != nil {
		return nil, err
	}
	limited.N = math.MaxInt64
	return &bufferedPeerConn{Conn: conn, reader: reader}, nil
}

// Preserve any peer bytes already read alongside the CONNECT response.
type bufferedPeerConn struct {
	net.Conn
	reader *bufio.Reader
}

func (c *bufferedPeerConn) Read(b []byte) (int, error) {
	return c.reader.Read(b)
}
