package base

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"sync/atomic"
	"testing"
	"time"

	"github.com/armon/go-socks5"
	"github.com/mattn/go-ieproxy"
	"golang.org/x/net/http/httpproxy"
)

func TestSystemSOCKSRouteBypassAndSnapshot(t *testing.T) {
	settings := systemSOCKSSettings{
		host:                   "2001:db8::1",
		port:                   "1080",
		exceptions:             "*.local,169.254/16,10.20.0.0/16,*.excluded.test",
		excludeSimpleHostnames: true,
	}
	readCount := 0
	read := func() systemSOCKSSettings {
		readCount++
		return settings
	}
	legacy := func() ieproxy.ProxyConf {
		t.Fatal("SOCKS-only system config should not reload the legacy config")
		return ieproxy.ProxyConf{}
	}
	env := httpproxy.Config{NoProxy: "env-excluded.test"}
	route := loadSystemProxyRoute(env, read, legacy, nil)
	if !route.frozen || route.snapshotID == "" || route.poolID == "" {
		t.Fatal("missing frozen system SOCKS route identity")
	}
	for _, target := range []string{
		"http://target.test",
		"https://target.test",
	} {
		if value := snapshotProxyURL(t, route.handler, target); value != "socks5://[2001:db8::1]:1080" {
			t.Errorf("%s got %s", target, value)
		}
	}
	for _, target := range []string{
		"https://localhost", "http://127.0.0.2", "https://[::1]",
		"https://printer", "https://printer.local", "https://host.excluded.test",
		"https://169.254.7.1", "https://10.20.2.3", "https://env-excluded.test",
	} {
		if value := snapshotProxyURL(t, route.handler, target); value != "direct" {
			t.Errorf("%s bypass chose %s", target, value)
		}
	}
	same := loadSystemProxyRoute(env, read, legacy, nil)
	if same.poolID != route.poolID || same.snapshotID != route.snapshotID {
		t.Fatal("identical SOCKS settings changed route identity")
	}
	settings.excludeSimpleHostnames = false
	settings.port = "1081"
	updated := loadSystemProxyRoute(env, read, legacy, nil)
	if updated.poolID == route.poolID || updated.snapshotID == route.snapshotID {
		t.Fatal("changed SOCKS settings did not update route identity")
	}
	if snapshotProxyURL(t, updated.handler, "https://printer") != "socks5://[2001:db8::1]:1081" ||
		snapshotProxyURL(t, route.handler, "https://printer") != "direct" ||
		snapshotProxyURL(t, route.handler, "https://target.test") != "socks5://[2001:db8::1]:1080" {
		t.Fatal("snapshot did not retain its original route")
	}
	if readCount != 3 {
		t.Fatalf("three system route loads made %d platform reads", readCount)
	}
}

func TestSystemProxyEnvironmentAndPACPriority(t *testing.T) {
	socks := func() systemSOCKSSettings {
		t.Fatal("environment proxy should not read the system settings")
		return systemSOCKSSettings{}
	}
	legacy := func() ieproxy.ProxyConf {
		t.Fatal("environment proxy should not read the legacy configuration")
		return ieproxy.ProxyConf{}
	}
	env := httpproxy.Config{HTTPSProxy: "http://env-proxy.invalid:8080", NoProxy: "env-excluded.test"}
	route := loadSystemProxyRoute(env, socks, legacy, nil)
	if !route.frozen ||
		snapshotProxyURL(t, route.handler, "https://target.test") != "http://env-proxy.invalid:8080" ||
		snapshotProxyURL(t, route.handler, "https://env-excluded.test") != "direct" ||
		snapshotProxyURL(t, route.handler, "http://target.test") != "direct" {
		t.Fatal("environment proxy selection changed")
	}

	route = loadSystemProxyRoute(httpproxy.Config{},
		func() systemSOCKSSettings { return systemSOCKSSettings{} },
		func() ieproxy.ProxyConf {
			return ieproxy.ProxyConf{Automatic: ieproxy.ProxyScriptConf{
				Active: true, PreConfiguredURL: "https://configuration.test/proxy.pac",
			}}
		},
		func() func(*http.Request) (*url.URL, error) {
			return http.ProxyURL(&url.URL{Scheme: "http", Host: "pac-proxy.invalid:3128"})
		})
	if route.frozen || route.snapshotID != "" || route.poolID == "" ||
		snapshotProxyURL(t, route.handler, "https://target.test") != "http://pac-proxy.invalid:3128" {
		t.Fatal("PAC routing or snapshot eligibility changed")
	}
}

func TestSystemProxyPublicRouteAndSnapshotShareEffectivePolicy(t *testing.T) {
	const destination = "https://target.test"
	const first = "http://proxy-a.invalid:8080"
	const second = "http://proxy-b.invalid:8081"
	t.Setenv("HTTPS_PROXY", first)
	t.Setenv("NO_PROXY", "bypassed.test")
	system := &DownloaderProxyConfig{Enable: true, System: true}
	handler, policy := system.HandlerAndPolicyID()
	snapshot, snapshotID, frozen := CaptureProxySnapshot(nil, system)
	if !frozen || snapshotID == "" || policy != system.PolicyID() ||
		snapshotProxyURL(t, handler, destination) != first ||
		snapshotProxyURL(t, system.ToHandler(), destination) != first ||
		snapshotProxyURL(t, snapshot, destination) != first {
		t.Fatal("following system settings selected inconsistent routes or identities")
	}

	t.Setenv("HTTPS_PROXY", second)
	updated, updatedPolicy := system.HandlerAndPolicyID()
	updatedSnapshot, updatedID, updatedFrozen := CaptureProxySnapshot(nil, system)
	if !updatedFrozen || updatedID == snapshotID || updatedPolicy == policy ||
		updatedPolicy != system.PolicyID() ||
		snapshotProxyURL(t, updated, destination) != second ||
		snapshotProxyURL(t, updatedSnapshot, destination) != second ||
		snapshotProxyURL(t, snapshot, destination) != first {
		t.Fatal("effective environment change did not refresh routes immediately")
	}
	for _, request := range []*RequestProxy{
		{Mode: RequestProxyModeNone},
		{Mode: RequestProxyModeCustom, Scheme: "socks5", Host: "custom-proxy.invalid:1080"},
	} {
		expected := "direct"
		if request.Mode == RequestProxyModeCustom {
			expected = "socks5://custom-proxy.invalid:1080"
		}
		handler, _, ok := CaptureProxySnapshot(request, system)
		if !ok || snapshotProxyURL(t, handler, destination) != expected {
			t.Errorf("explicit request mode %s did not override system settings", request.Mode)
		}
	}
}

type systemSOCKSFixtureResolver struct {
	calls *atomic.Int32
}

const systemSOCKSFixtureHost = "proxy-origin.invalid"

func (r systemSOCKSFixtureResolver) Resolve(ctx context.Context, name string) (context.Context, net.IP, error) {
	r.calls.Add(1)
	if name != systemSOCKSFixtureHost {
		return ctx, nil, fmt.Errorf("unexpected SOCKS destination %q", name)
	}
	return ctx, net.IPv4(127, 0, 0, 1), nil
}

func TestSystemSOCKSRouteTransfersViaLoopbackProxy(t *testing.T) {
	const payload = "system SOCKS route fixture"
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		io.WriteString(w, payload)
	}))
	t.Cleanup(origin.Close)
	originURL, err := url.Parse(origin.URL)
	if err != nil {
		t.Fatal(err)
	}
	originURL.Host = net.JoinHostPort(systemSOCKSFixtureHost, originURL.Port())

	var resolves atomic.Int32
	server, err := socks5.New(&socks5.Config{Resolver: systemSOCKSFixtureResolver{calls: &resolves}})
	if err != nil {
		t.Fatal(err)
	}
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	served := make(chan error, 1)
	go func() { served <- server.Serve(ln) }()
	t.Cleanup(func() {
		ln.Close()
		<-served
	})
	host, port, err := net.SplitHostPort(ln.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	route := socksSystemProxyRoute(systemSOCKSSettings{host: host, port: port}, "")
	transport := &http.Transport{Proxy: route.handler}
	t.Cleanup(transport.CloseIdleConnections)
	client := &http.Client{Transport: transport, Timeout: 5 * time.Second}
	response, err := client.Get(originURL.String())
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	bytes, err := io.ReadAll(response.Body)
	if err != nil || response.StatusCode != http.StatusOK || string(bytes) != payload || resolves.Load() != 1 {
		t.Fatalf("status=%d payload=%q proxy resolutions=%d error=%v", response.StatusCode, bytes, resolves.Load(), err)
	}
}
