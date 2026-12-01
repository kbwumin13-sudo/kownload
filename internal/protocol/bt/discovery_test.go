package bt

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/anacrolix/dht/v2"
	"github.com/anacrolix/dht/v2/krpc"
)

func TestBTDiscoveryKeepsTrackerTiers(t *testing.T) {
	seen := make(map[string]struct{})
	bundled := validTrackerTiers([][]string{
		{" http://tracker.example/first", "ftp://tracker.example/ignored", "udp://tracker.example:6881"},
		{"http://tracker.example/first", "wss://tracker.example/socket"},
	}, seen)
	extra := validTrackerTiers([][]string{
		{"udp://tracker.example:6881"}, {"udp6://[2001:db8::2]:6969"}, {"missing-host"},
	}, seen)
	if want := [][]string{{"http://tracker.example/first", "udp://tracker.example:6881"}, {"wss://tracker.example/socket"}}; !reflect.DeepEqual(bundled, want) {
		t.Fatalf("bundled tracker tiers = %v, want %v", bundled, want)
	}
	if want := [][]string{{"udp6://[2001:db8::2]:6969"}}; !reflect.DeepEqual(extra, want) {
		t.Fatalf("external tracker tiers = %v, want %v", extra, want)
	}
}

func TestBTHandshakeUsesKownloadVersion(t *testing.T) {
	offlineClient(t)
	f := buildFetcher().(*Fetcher)
	if err := f.Resolve(&base.Request{URL: "testdata/test.torrent"}, &base.Options{Path: t.TempDir()}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = f.Close() })
	peerID := SharedClient().PeerID()
	if !strings.HasPrefix(string(peerID[:]), "-KW"+bep20Version(base.Version)+"-") || bep20Version("1.9.3-kownload.45") != "1930" {
		t.Fatalf("unexpected handshake peer ID prefix %.8q", peerID[:])
	}
}

func TestBTBootstrapColdSharesFastResultsAcrossClients(t *testing.T) {
	slowStarted := make(chan struct{})
	releaseSlow := make(chan struct{})
	allowFast := make(chan struct{})
	var calls atomic.Int32
	dns := bootstrapDNS{
		hostPorts: []string{"slow.test:6881", "broken.test:6881", "fast.test:25401"},
		timeout:   4 * time.Second,
		lookup: func(ctx context.Context, network, host string) ([]netip.Addr, error) {
			calls.Add(1)
			if network != "ip" {
				return nil, errors.New("lookup did not request both address families")
			}
			switch host {
			case "slow.test":
				close(slowStarted)
				select {
				case <-ctx.Done():
					return nil, ctx.Err()
				case <-releaseSlow:
					return []netip.Addr{netip.MustParseAddr("192.0.2.9")}, nil
				}
			case "fast.test":
				select {
				case <-ctx.Done():
					return nil, ctx.Err()
				case <-allowFast:
					return []netip.Addr{netip.MustParseAddr("192.0.2.8"), netip.MustParseAddr("2001:db8::8")}, nil
				}
			default:
				return nil, &net.DNSError{IsNotFound: true}
			}
		},
	}
	var warm recentDHTBootstrap
	v4 := fetchBootstrapNodes(warm.startingNodes("udp4", &dns))
	v6 := fetchBootstrapNodes(warm.startingNodes("udp6", &dns))
	select {
	case <-slowStarted:
	case <-time.After(time.Second):
		t.Fatal("slow lookup did not start")
	}
	close(allowFast)
	requireBootstrapNodes(t, v4, "192.0.2.8:25401")
	requireBootstrapNodes(t, v6, "[2001:db8::8]:25401")
	close(releaseSlow)
	dns.mu.Lock()
	changed := dns.changed
	dns.mu.Unlock()
	if changed != nil {
		select {
		case <-changed:
		case <-time.After(time.Second):
			t.Fatal("successful background lookup did not publish")
		}
	}
	requireBootstrapNodes(t, fetchBootstrapNodes(warm.startingNodes("udp4", &dns)), "192.0.2.8:25401", "192.0.2.9:6881")
	if calls.Load() != 3 {
		t.Fatalf("shared cache resolved the three hosts %d times", calls.Load())
	}
}

func TestBTBootstrapRecentNodesDoNotWaitForDNS(t *testing.T) {
	now := time.Now()
	node := func(ip string, port int) krpc.NodeInfo {
		return krpc.NodeInfo{Addr: krpc.NodeAddr{IP: net.ParseIP(ip), Port: port}}
	}
	nodes := []krpc.NodeInfo{
		node("192.0.2.4", 6881), node("192.0.2.4", 6881), node("192.168.1.2", 6881), node("192.0.2.5", 0),
	}
	var warm recentDHTBootstrap
	warm.update(nodes, now)
	allowDNS := make(chan struct{})
	dns := bootstrapDNS{
		hostPorts: []string{"official.test:6881"},
		timeout:   4 * time.Second,
		lookup: func(ctx context.Context, _, _ string) ([]netip.Addr, error) {
			select {
			case <-ctx.Done():
				return nil, ctx.Err()
			case <-allowDNS:
				return []netip.Addr{netip.MustParseAddr("192.0.2.8")}, nil
			}
		},
	}
	get := warm.startingNodes("udp4", &dns)
	requireBootstrapNodes(t, fetchBootstrapNodes(get), "192.0.2.4:6881")
	close(allowDNS)
	requireBootstrapNodes(t, fetchBootstrapNodes(func() ([]dht.Addr, error) { return dns.nodes("udp4", true) }), "192.0.2.8:6881")
	requireBootstrapNodes(t, fetchBootstrapNodes(get), "192.0.2.4:6881", "192.0.2.8:6881")
	warm.update(nodes, now.Add(-bootstrapLifetime))
	requireBootstrapNodes(t, fetchBootstrapNodes(warm.startingNodes("udp4", &dns)), "192.0.2.8:6881")
}

func TestBTBootstrapDNSCanRecoverAfterTimeout(t *testing.T) {
	var calls atomic.Int32
	var recovered atomic.Bool
	dns := bootstrapDNS{
		hostPorts: []string{"stalled.test:6881"},
		timeout:   30 * time.Millisecond,
		lookup: func(ctx context.Context, _, _ string) ([]netip.Addr, error) {
			calls.Add(1)
			if recovered.Load() {
				return []netip.Addr{netip.MustParseAddr("192.0.2.8")}, nil
			}
			<-ctx.Done()
			return nil, ctx.Err()
		},
	}
	for range 2 {
		addresses, err := dns.nodes("udp4", true)
		if len(addresses) != 0 || !errors.Is(err, errNoBootstrapAddresses) {
			t.Fatalf("unavailable DNS returned %v, %v", addresses, err)
		}
	}
	if calls.Load() != 1 {
		t.Fatalf("a new task repeated the failed DNS query %d times", calls.Load())
	}
	recovered.Store(true)
	dns.mu.Lock()
	dns.next = time.Now().Add(-time.Second)
	dns.mu.Unlock()
	requireBootstrapNodes(t, fetchBootstrapNodes(func() ([]dht.Addr, error) { return dns.nodes("udp4", true) }), "192.0.2.8:6881")
}

type bootstrapTestResult struct {
	addresses []dht.Addr
	err       error
}

func fetchBootstrapNodes(get dht.StartingNodesGetter) <-chan bootstrapTestResult {
	done := make(chan bootstrapTestResult, 1)
	go func() {
		addresses, err := get()
		done <- bootstrapTestResult{addresses, err}
	}()
	return done
}

func requireBootstrapNodes(t *testing.T, done <-chan bootstrapTestResult, want ...string) {
	t.Helper()
	select {
	case result := <-done:
		var got []string
		for _, address := range result.addresses {
			got = append(got, address.String())
		}
		if result.err != nil || !reflect.DeepEqual(got, want) {
			t.Fatalf("bootstrap returned %v, %v, want %v", got, result.err, want)
		}
	case <-time.After(time.Second):
		t.Fatal("bootstrap waited for an unnecessary DNS result")
	}
}
