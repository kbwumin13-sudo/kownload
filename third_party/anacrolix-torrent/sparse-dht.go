package torrent

import (
	"context"
	"net"
	"time"

	"github.com/anacrolix/dht/v2"
	"github.com/anacrolix/dht/v2/krpc"
	pp "github.com/anacrolix/torrent/peer_protocol"
)

// Lookups do not publish the client. Keep the regular announce_peer cadence,
// also for hybrid torrents that have two short infohashes.
type dhtPeerLookup interface {
	LookupTorrentPeers([20]byte) (DhtAnnounce, error)
}

func (s AnacrolixDhtServerWrapper) LookupTorrentPeers(hash [20]byte) (DhtAnnounce, error) {
	ann, err := s.AnnounceTraversal(hash)
	if err != nil {
		return nil, err
	}
	return anacrolixDhtAnnounceWrapper{ann}, nil
}

// A live socket does not imply the peer can send BEP 9 metadata.
// Keep every connection; only look for alternatives after a grace period.
// The caller holds the client lock.
func (t *Torrent) needsDHTLookup() bool {
	if t.closed.IsSet() || t.isPrivate() || !t.wantOutgoingConns() || !t.needData() ||
		len(t.halfOpen) != 0 || t.peers.Len() != 0 || t.hasActiveWebseedRequests() {
		return false
	}
	now := time.Now()
	if t.haveInfo() {
		if !t.idlePayload && t.dataDownloadDisallowed.Bool() {
			return false
		}
		if len(t.conns) == 0 {
			return true
		}
		// An established socket need not cover the remaining selection.
		// Preserve slow contributors and allow time for bitfields/unchokes.
		if now.Sub(t.lastPayload) < 30*time.Second {
			return false
		}
		for c := range t.conns {
			if c.completedHandshake.IsZero() || now.Sub(c.completedHandshake) < 12*time.Second || !c.requestState.Requests.IsEmpty() {
				return false
			}
			if c.peerHasWantedPieces() && (!c.peerChoking || now.Sub(c.completedHandshake) < 45*time.Second) {
				return false
			}
		}
		return true
	}
	if now.Sub(t.lastMetadataProgress) < 15*time.Second {
		return false
	}
	for c := range t.conns {
		grace := 5 * time.Second
		if c.PeerExtensionIDs[pp.ExtensionNameMetadata] != 0 {
			grace = 15 * time.Second
		} else if !c.PeerExtensionBytes.SupportsExtended() {
			// BEP 9 needs BEP 10. Waiting for the extended handshake cannot
			// provide metadata from this peer. Keep the connection for later.
			grace = 0
		}
		if c.completedHandshake.IsZero() || now.Sub(c.completedHandshake) < grace {
			return false
		}
	}
	return true
}

func (t *Torrent) lookupAfterEmptyRound(s dhtPeerLookup, until <-chan time.Time) bool {
	t.cl.lock()
	var hashes [][20]byte
	if t.needsDHTLookup() {
		t.eachShortInfohash(func(h [20]byte) { hashes = append(hashes, h) })
	}
	t.cl.unlock()
	for _, h := range hashes {
		select {
		case <-until:
			return false
		case <-t.closed.Done():
			return false
		default:
		}
		t.cl.lock()
		if !t.needsDHTLookup() {
			t.cl.unlock()
			break
		}
		t.extraDHTLookups++
		t.cl.unlock()
		ann, err := s.LookupTorrentPeers(h)
		if err != nil {
			continue
		}
		done := make(chan struct{})
		go func() { defer close(done); t.consumeDhtAnnouncePeers(ann.Peers()) }()
		select {
		case <-until:
			ann.Close()
			return false
		case <-t.closed.Done():
			ann.Close()
			return false
		case <-done:
			ann.Close()
		}
	}
	return true
}

// Some public routers fill a whole reply with copies of one address.
// An empty lookup then had only one real next hop. Distinguish this from
// a silent network and from normal responses without any torrent peers.
type dhtReferralState struct {
	repeated bool
	diverse  bool
}

func dhtFamily(ip net.IP) int {
	if ip.To4() != nil {
		return 0
	}
	return 1
}

func (r *dhtReferralState) observe(v dht.PeersValues) {
	if r.diverse {
		return
	}
	var nodes []krpc.NodeInfo = v.Return.Nodes
	if dhtFamily(v.NodeInfo.Addr.IP) == 1 {
		nodes = v.Return.Nodes6
	}
	if len(nodes) < 2 {
		return
	}
	first := nodes[0].Addr
	if first.Port == 0 || first.IP == nil {
		return
	}
	for _, n := range nodes[1:] {
		if n.Addr.Port != first.Port || !n.Addr.IP.Equal(first.IP) {
			r.diverse = true
			return
		}
	}
	r.repeated = true
}

func (t *Torrent) collapsedDHT(family int) bool {
	t.cl.lock()
	defer t.cl.unlock()
	r := t.dhtReferrals[family]
	return r.repeated && !r.diverse && t.dhtCandidates == 0 && !t.haveInfo() && t.needsDHTLookup()
}

// A returned address is not a live peer. Once all candidates have been
// tried, an empty torrent needs the same early lookups as a bare magnet.
// Reuse the existing budget and keep the last long retry for late suppliers.
func (t *Torrent) coldRetryDelay(i int, delay time.Duration) time.Duration {
	early := [...]time.Duration{2 * time.Second, 6 * time.Second, 20 * time.Second}
	if i >= len(early) || delay <= early[i] {
		return delay
	}
	t.cl.lock()
	defer t.cl.unlock()
	if t.lastPayload.IsZero() && (len(t.conns) == 0 || !t.haveInfo()) && t.needsDHTLookup() {
		return early[i]
	}
	return delay
}

// Share one recovery across simultaneous cold magnets on the same socket.
func (t *Torrent) claimDHTRefresh(family int, now time.Time) bool {
	cl := t.cl
	cl.lock()
	defer cl.unlock()
	if now.Sub(cl.lastDHTRefresh[family]) < time.Minute || t.haveInfo() || !t.needsDHTLookup() {
		return false
	}
	cl.lastDHTRefresh[family] = now
	return true
}

// The first get_peers traversal often runs before the DHT has a useful
// routing table. Only retry after it has ended, never in parallel with it.
func (t *Torrent) waitDHTRound(s DhtServer, done <-chan struct{}, interval time.Duration, delays []time.Duration) {
	deadline := time.NewTimer(interval)
	defer deadline.Stop()
	if lookup, ok := s.(dhtPeerLookup); ok {
		select {
		case <-t.closed.Done():
			return
		case <-deadline.C:
			return
		case <-done:
		}
		var family int
		native, realSocket := s.(AnacrolixDhtServerWrapper)
		if realSocket {
			addr, ok := native.Addr().(*net.UDPAddr)
			realSocket = ok && addr != nil
			if realSocket {
				family = dhtFamily(addr.IP)
			}
		}
		for i, delay := range delays {
			// Move the first two read-only retries forward, without adding hash lookups
			// or changing announce_peer. Never overlap an unfinished traversal.
			if realSocket && i < 2 && t.collapsedDHT(family) {
				delay = min(delay, time.Second*time.Duration(1+2*i))
				if i == 0 && native.Server.Stats().GoodNodes < 2 && t.claimDHTRefresh(family, time.Now()) {
					// Refill the shared table with find_node, never another torrent
					// announce. The server serializes this with its own maintenance.
					ctx, cancel := context.WithTimeout(t.getInfoCtx, delay)
					go func() {
						defer cancel()
						_, _ = native.BootstrapContext(ctx)
					}()
				}
			}
			timer := time.NewTimer(t.coldRetryDelay(i, delay))
			select {
			case <-t.closed.Done():
				timer.Stop()
				return
			case <-deadline.C:
				timer.Stop()
				return
			case <-timer.C:
			}
			if !t.lookupAfterEmptyRound(lookup, deadline.C) {
				return
			}
		}
	}
	select {
	case <-t.closed.Done():
	case <-deadline.C:
	}
}
