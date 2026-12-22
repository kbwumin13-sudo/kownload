package bt

import (
	"context"
	"github.com/anacrolix/dht/v2/krpc"
	"net"
	"net/netip"
	"testing"
	"time"
)

type fakeHints struct{ v hintSnapshot }

func (s *fakeHints) Load(dst any) (bool, error) { *dst.(*hintSnapshot) = s.v; return true, nil }
func (s *fakeHints) Save(src any) error         { s.v = src.(hintSnapshot); return nil }
func (s *fakeHints) Delete() error              { return nil }
func TestBTRespondersAcrossRestart(t *testing.T) {
	now := time.Now()
	store := new(fakeHints)
	fm := new(FetcherManager)
	fm.SetStateStore(store)
	for _, ip := range []string{"127.0.0.1", "192.168.1.1", "198.18.0.2", "100.64.1.1", "0.0.0.0", "::1", "fc00::1", "1.2.3.4", "1.2.3.4", "1.2.3.5", "1.2.3.6", "2606:4700:4700::1111"} {
		fm.hints.remember(krpc.NodeAddr{IP: net.ParseIP(ip), Port: 6881})
	}
	fm.hints.save()
	if len(store.v.Nodes) != 3 {
		t.Fatalf("want two v4, one v6, got %v", store.v)
	}
	restarted := new(FetcherManager)
	restarted.SetStateStore(store)
	warm := restarted.hints
	if len(warm.starting("udp4", now.Add(time.Second))) != 2 || len(warm.starting("udp6", now.Add(time.Second))) != 1 {
		t.Fatal("family mismatch")
	}
	if len(warm.starting("udp", now.Add(hintTTL+time.Minute))) != 0 {
		t.Fatal("expired hints returned")
	}
	store.v.Nodes = []dhtHint{{"127.0.0.1:9000", now.Unix()}, {"9.9.9.9:1", now.Add(time.Hour).Unix()}, {"corrupt", now.Unix()}}
	restarted.SetStateStore(store)
	if len(restarted.hints.nodes) != 0 {
		t.Fatal("unsafe disk hint returned")
	}
	for i := 1; i < 120; i++ {
		warm.add(netip.AddrPortFrom(netip.AddrFrom4([4]byte{11, 1, byte(i), 1}), 6550), now.Unix())
	}
	if len(warm.snapshot(now).Nodes) != hintCapacity {
		t.Fatal("cache was not bounded")
	}
}

func TestBTStoredHintsStillUseFreshDNS(t *testing.T) {
	h := new(routingHints)
	h.add(netip.MustParseAddrPort("1.2.3.4:6881"), time.Now().Unix())
	var warm recentDHTBootstrap
	for _, blocked := range []bool{false, true} {
		unblock := make(chan struct{})
		dns := &bootstrapDNS{hostPorts: []string{"fixture.invalid:6881"}, timeout: time.Second, lookup: func(ctx context.Context, _, _ string) ([]netip.Addr, error) {
			if blocked {
				select {
				case <-unblock:
				case <-ctx.Done():
					return nil, ctx.Err()
				}
			}
			return []netip.Addr{netip.MustParseAddr("192.0.2.1")}, nil
		}}
		t0 := time.Now()
		seeds, err := warm.startingNodesWithHints("udp4", dns, h)()
		close(unblock)
		if err != nil || time.Since(t0) > 500*time.Millisecond || len(seeds) != map[bool]int{false: 2, true: 1}[blocked] {
			t.Fatal(blocked, len(seeds), err)
		}
	}
}

func TestBTBurstFromOneSubnetCannotEvictOtherResponders(t *testing.T) {
	h := new(routingHints)
	now := time.Now()
	for i := byte(1); i <= 40; i++ {
		h.add(netip.AddrPortFrom(netip.AddrFrom4([4]byte{11, i, 1, 1}), 6881), now.Unix())
	}
	for i := byte(1); i <= 70; i++ {
		h.add(netip.AddrPortFrom(netip.AddrFrom4([4]byte{11, 99, 2, i}), 6881), now.Unix())
	}
	if n := len(h.snapshot(now).Nodes); n != 42 {
		t.Fatalf("lost independent responders; retained %d", n)
	}
}
