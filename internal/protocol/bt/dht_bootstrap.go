package bt

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"strconv"
	"sync"
	"time"

	"github.com/anacrolix/dht/v2"
	"github.com/anacrolix/dht/v2/krpc"
	"github.com/anacrolix/torrent"
)

const (
	bootstrapLifetime   = 15 * time.Minute
	maxRecentNodes      = 32
	bootstrapDNSRefresh = 5 * time.Minute
	bootstrapDNSRetry   = 15 * time.Second
	bootstrapDNSGather  = 75 * time.Millisecond
	maxBootstrapLookups = 8
)

var (
	errNoBootstrapAddresses = errors.New("DHT bootstrap DNS returned no usable addresses")
	bootstrapDomains        = bootstrapDNS{
		hostPorts: dht.DefaultGlobalBootstrapHostPorts,
		lookup:    net.DefaultResolver.LookupNetIP,
		timeout:   3 * time.Second,
	}
)

// bootstrapDNS shares one refresh between both address families and all clients.
type bootstrapDNS struct {
	hostPorts []string
	lookup    func(context.Context, string, string) ([]netip.Addr, error)
	timeout   time.Duration

	mu      sync.Mutex
	cached  []dht.Addr
	pending []dht.Addr
	until   time.Time
	next    time.Time
	changed chan struct{} // non-nil while a refresh is running
}

func (r *bootstrapDNS) nodes(network string, wait bool) ([]dht.Addr, error) {
	return r.resolveSeeds(network, wait, false)
}

// After a restart an old routing hint may have vanished. Give DNS the same
// short gathering window as a warm DNS result, never its full timeout.
func (r *bootstrapDNS) resolveSeeds(network string, wait, haveHints bool) ([]dht.Addr, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	now := time.Now()
	if r.changed == nil && !now.Before(r.next) {
		r.changed = make(chan struct{})
		go r.refresh()
	}
	var gather <-chan time.Time
	gathered := false
	for {
		var cached []dht.Addr
		if time.Now().Before(r.until) {
			cached = bootstrapAddresses(network, r.cached)
		}
		addresses := bootstrapAddresses(network, r.pending, cached)
		if !wait || (haveHints && gathered) || len(addresses) > 0 && (len(cached) > 0 || r.changed == nil || gathered) {
			return addresses, nil
		}
		if r.changed == nil {
			if haveHints {
				return addresses, nil
			}
			return nil, errNoBootstrapAddresses
		}
		if (haveHints || len(addresses) > 0) && gather == nil {
			// Give other responsive hosts a brief chance to join the first traversal.
			timer := time.NewTimer(bootstrapDNSGather)
			defer timer.Stop()
			gather = timer.C
		}
		changed := r.changed
		r.mu.Unlock()
		select {
		case <-changed:
		case <-gather:
			gathered = true
		}
		r.mu.Lock()
	}
}

func (r *bootstrapDNS) refresh() {
	ctx, cancel := context.WithTimeout(context.Background(), r.timeout)
	defer cancel()
	hosts := make(chan string, len(r.hostPorts))
	for _, host := range r.hostPorts {
		hosts <- host
	}
	close(hosts)
	results := make(chan []dht.Addr, len(r.hostPorts))
	for range min(len(r.hostPorts), maxBootstrapLookups) {
		go func() {
			for host := range hosts {
				if ctx.Err() != nil {
					return
				}
				results <- r.resolve(ctx, host)
			}
		}()
	}
collect:
	for range r.hostPorts {
		var addresses []dht.Addr
		select {
		case addresses = <-results:
		case <-ctx.Done():
			break collect
		}
		if len(addresses) > 0 {
			r.mu.Lock()
			r.pending = append(r.pending, addresses...)
			close(r.changed)
			r.changed = make(chan struct{})
			r.mu.Unlock()
		}
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	now := time.Now()
	r.next = now.Add(bootstrapDNSRetry)
	if len(r.pending) > 0 {
		r.cached = r.pending
		r.until = now.Add(bootstrapLifetime)
		r.next = now.Add(bootstrapDNSRefresh)
	}
	r.pending = nil
	close(r.changed)
	r.changed = nil
}

func (r *bootstrapDNS) resolve(ctx context.Context, hostPort string) []dht.Addr {
	host, portText, err := net.SplitHostPort(hostPort)
	if err != nil {
		return nil
	}
	port, err := strconv.ParseUint(portText, 10, 16)
	if err != nil || port == 0 {
		return nil
	}
	ips, err := r.lookup(ctx, "ip", host)
	if err != nil {
		return nil
	}
	var addresses []dht.Addr
	for _, ip := range ips {
		if ip.IsValid() {
			addr := netip.AddrPortFrom(ip.Unmap(), uint16(port))
			addresses = append(addresses, dht.NewAddr(net.UDPAddrFromAddrPort(addr)))
		}
	}
	return addresses
}

func bootstrapAddresses(network string, groups ...[]dht.Addr) []dht.Addr {
	var addresses []dht.Addr
	seen := make(map[string]struct{})
	for _, group := range groups {
		for _, address := range group {
			ip4 := address.IP().To4() != nil
			if network == "udp4" && !ip4 || network == "udp6" && ip4 {
				continue
			}
			key := address.String()
			if _, exists := seen[key]; !exists {
				seen[key] = struct{}{}
				addresses = append(addresses, address)
			}
		}
	}
	return addresses
}

// A process-local bootstrap cache preserves useful routing hints between
// successive previews. Access to the cache is serialized by the client lock.
type recentDHTBootstrap struct {
	entries []dht.Addr
	until   time.Time
}

func (b *recentDHTBootstrap) remember(client *torrent.Client, now time.Time) {
	var nodes []krpc.NodeInfo
	for _, server := range client.DhtServers() {
		if native, ok := server.(torrent.AnacrolixDhtServerWrapper); ok {
			nodes = append(nodes, native.Nodes()...)
		}
	}
	b.update(nodes, now)
}

func (b *recentDHTBootstrap) update(nodes []krpc.NodeInfo, now time.Time) {
	var addresses []dht.Addr
	seen := make(map[string]struct{})
	for _, node := range nodes {
		ip, port := node.Addr.IP, node.Addr.Port
		if !ip.IsGlobalUnicast() || ip.IsPrivate() || port <= 0 || port > 65535 {
			continue
		}
		address := dht.NewAddr(node.Addr.UDP())
		if _, exists := seen[address.String()]; exists {
			continue
		}
		seen[address.String()] = struct{}{}
		addresses = append(addresses, address)
		if len(addresses) == maxRecentNodes {
			break
		}
	}
	if len(addresses) != 0 {
		b.entries, b.until = addresses, now.Add(bootstrapLifetime)
	}
}

func (b *recentDHTBootstrap) configure(config *dht.ServerConfig) {
	b.configureWithHints(config, nil)
}
func (b *recentDHTBootstrap) configureWithHints(config *dht.ServerConfig, hints *routingHints) {
	// UDPAddr.Network reports "udp" for both IPv4 and IPv6 sockets.
	network := "udp"
	if addr, ok := config.Conn.LocalAddr().(*net.UDPAddr); ok && len(addr.IP) > 0 {
		network = "udp6"
		if addr.IP.To4() != nil {
			network = "udp4"
		}
	}
	config.StartingNodes = b.startingNodesWithHints(network, &bootstrapDomains, hints)
}

func (b *recentDHTBootstrap) startingNodes(network string, dns *bootstrapDNS) dht.StartingNodesGetter {
	return b.startingNodesWithHints(network, dns, nil)
}
func (b *recentDHTBootstrap) startingNodesWithHints(network string, dns *bootstrapDNS, hints *routingHints) dht.StartingNodesGetter {
	entries, expires := b.entries, b.until
	return func() ([]dht.Addr, error) {
		var recent []dht.Addr
		if time.Now().Before(expires) {
			recent = bootstrapAddresses(network, entries)
		}
		warm := len(recent) > 0
		if hints != nil {
			recent = bootstrapAddresses(network, recent, hints.starting(network, time.Now()))
		}
		defaults, err := dns.resolveSeeds(network, !warm, len(recent) > 0)
		return bootstrapAddresses(network, recent, defaults), err
	}
}
