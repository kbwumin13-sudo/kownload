package torrent

import (
	"time"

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
		for _, delay := range delays {
			timer := time.NewTimer(delay)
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
