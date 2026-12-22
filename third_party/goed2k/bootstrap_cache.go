package goed2k

import (
	"math/bits"

	"github.com/monkeyWie/goed2k/protocol"
	"github.com/monkeyWie/goed2k/protocol/kad"
)

// A legacy nodes.dat importer reversed the IPv4 octets. Never reverse a
// persisted address speculatively: require the same nonzero node ID, UDP
// port and byte-reversed address in a new, successfully parsed seed list.
// Only the derived routing table is rebuilt. Self ID, credits and transfer
// resume data are separate from this cache.
func (t *DHTTracker) prioritizeFreshSeeds(nodes *kad.NodesDat) func() {
	if len(nodes.Contacts) == 0 || len(t.nodes) == 0 {
		return nil
	}
	fresh := make(map[protocol.Hash]bool, len(nodes.Contacts))
	stale := make(map[string]bool)
	for _, entry := range nodes.Contacts {
		ep := entry.Endpoint
		if entry.ID.Hash.IsZero() || ep.UDPPort == 0 || ep.IP == 0 {
			continue
		}
		fresh[entry.ID.Hash] = true
		if bits.ReverseBytes32(ep.IP) == ep.IP {
			continue
		}
		ep.IP = bits.ReverseBytes32(ep.IP)
		key := udpAddrFromKad(ep).String()
		if old := t.nodes[key]; old != nil && old.Seed && old.ID.Hash.Equal(entry.ID.Hash) {
			stale[key] = true
		}
	}
	if len(stale) == 0 {
		return nil
	}
	for key := range stale {
		delete(t.nodes, key)
	}
	old := t.table
	t.table = newKadRoutingTable(t.selfID, old.bucketSize)
	for key, addr := range old.routerNodes {
		if !stale[key] {
			t.table.AddRouterNode(addr)
		}
	}
	return func() {
		for _, node := range t.nodes {
			if node == nil || fresh[node.ID.Hash] {
				continue
			}
			if node.Pinged {
				t.table.NodeSeen(node)
			} else {
				t.table.HeardAbout(node)
			}
		}
	}
}
