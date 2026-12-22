package bt

import (
	"net"
	"net/netip"
	"sync"
	"time"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/anacrolix/dht/v2"
	"github.com/anacrolix/dht/v2/krpc"
)

const (
	hintTTL      = 6 * time.Hour
	hintCapacity = 48
)

type dhtHint struct {
	Address string
	Seen    int64
}
type hintSnapshot struct {
	Version int
	Nodes   []dhtHint
}

// One bounded cache for the downloader's default route. Never persist info
// hashes, queries, tracker URLs, remote file peers or local network addresses.
type routingHints struct {
	mu    sync.Mutex
	store fetcher.ProtocolStateStore
	nodes []dhtHint // newest first
}

var excludedHints = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"), netip.MustParsePrefix("100.64.0.0/10"),
	netip.MustParsePrefix("198.18.0.0/15"), netip.MustParsePrefix("240.0.0.0/4"),
	netip.MustParsePrefix("192.0.2.0/24"), netip.MustParsePrefix("198.51.100.0/24"),
	netip.MustParsePrefix("203.0.113.0/24"), netip.MustParsePrefix("2001:db8::/32"),
}

func validHint(a netip.AddrPort) bool {
	ip := a.Addr().Unmap()
	if a.Port() == 0 || !ip.IsGlobalUnicast() || ip.IsPrivate() || ip.Zone() != "" {
		return false
	}
	for _, prefix := range excludedHints {
		if prefix.Contains(ip) {
			return false
		}
	}
	return true
}

func (h *routingHints) remember(node krpc.NodeAddr) {
	if node.Port < 1 || node.Port > 65535 {
		return
	}
	h.add(node.UDP().AddrPort(), time.Now().Unix())
}
func hintPrefix(ip netip.Addr) netip.Prefix {
	bits := 48
	if ip.Is4() {
		bits = 24
	}
	return netip.PrefixFrom(ip, bits).Masked()
}

func (h *routingHints) add(a netip.AddrPort, seen int64) {
	if !validHint(a) {
		return
	}
	a = netip.AddrPortFrom(a.Addr().Unmap(), a.Port())
	addr := a.String()
	h.mu.Lock()
	defer h.mu.Unlock()
	// Enforce diversity before eviction. Filtering only during export
	// lets one busy subnet flush the entire cache before it is filtered.
	prefix := hintPrefix(a.Addr())
	count, remove := 0, -1
	for i, n := range h.nodes {
		if n.Address == addr {
			if n.Seen >= seen {
				return
			}
			remove = i
			break
		}
		other, err := netip.ParseAddrPort(n.Address)
		if err == nil && prefix.Contains(other.Addr()) {
			count++
			if count >= 2 {
				remove = i
			}
		}
	}
	if remove >= 0 {
		h.nodes = append(h.nodes[:remove], h.nodes[remove+1:]...)
	}
	if len(h.nodes) < hintCapacity {
		h.nodes = append(h.nodes, dhtHint{})
	}
	copy(h.nodes[1:], h.nodes)
	h.nodes[0] = dhtHint{addr, seen}
}

func (h *routingHints) snapshot(now time.Time) hintSnapshot {
	h.mu.Lock()
	defer h.mu.Unlock()
	out := hintSnapshot{Version: 1}
	// Do not let one network occupy every starting slot.
	prefixes := make(map[netip.Prefix]int)
	for _, n := range h.nodes {
		if n.Seen <= now.Add(-hintTTL).Unix() || n.Seen > now.Unix() {
			continue
		}
		a, e := netip.ParseAddrPort(n.Address)
		if e != nil || !validHint(a) {
			continue
		}
		prefix := hintPrefix(a.Addr())
		if prefixes[prefix] >= 2 {
			continue
		}
		prefixes[prefix]++
		out.Nodes = append(out.Nodes, n)
	}
	return out
}
func (h *routingHints) starting(network string, now time.Time) []dht.Addr {
	var nodes []dht.Addr
	for _, n := range h.snapshot(now).Nodes {
		a, _ := netip.ParseAddrPort(n.Address)
		nodes = append(nodes, dht.NewAddr(net.UDPAddrFromAddrPort(a)))
	}
	return bootstrapAddresses(network, nodes)
}

func (fm *FetcherManager) SetStateStore(store fetcher.ProtocolStateStore) {
	h := &routingHints{store: store}
	fm.hints = h
	var snapshot hintSnapshot
	if store == nil {
		return
	}
	ok, err := store.Load(&snapshot)
	if err != nil || !ok || snapshot.Version != 1 || len(snapshot.Nodes) > hintCapacity {
		return
	}
	now := time.Now()
	for i := len(snapshot.Nodes) - 1; i >= 0; i-- {
		n := snapshot.Nodes[i]
		a, e := netip.ParseAddrPort(n.Address)
		if e == nil && n.Seen > now.Add(-hintTTL).Unix() && n.Seen <= now.Unix() {
			h.add(a, n.Seen)
		}
	}
}

func (h *routingHints) save() {
	if h == nil || h.store == nil {
		return
	}
	// Optional warmup state must not make shutdown fail.
	snapshot := h.snapshot(time.Now())
	if len(snapshot.Nodes) > 0 {
		_ = h.store.Save(snapshot)
	}
}
