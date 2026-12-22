package torrent

import (
	"time"

	"github.com/RoaringBitmap/roaring/v2"
)

// PayloadActivity is a native swarm snapshot. No peer identifiers or addresses
// leave the client. Counters cover this torrent lifetime, including web seeds.
type PayloadActivity struct {
	RecentPeers               int
	ExtraDHTLookups           int
	DHTReplies, DHTCandidates int
	Trackers, DHT, PEX        int
	Available, Uncovered      int
	Retrying, IdlePayload     bool
	LastPayload               time.Time
	RedundantBytes            int64
}

func (t *Torrent) PayloadActivity() (out PayloadActivity) {
	t.cl.rLock()
	defer t.cl.rUnlock()
	out.ExtraDHTLookups = t.extraDHTLookups
	out.DHTReplies, out.DHTCandidates = t.dhtReplies, t.dhtCandidates
	out.Retrying = t.lastSourceRetry != nil
	out.IdlePayload = t.idlePayload
	out.LastPayload = t.lastPayload
	out.RedundantBytes = t.redundantBytes
	cutoff := time.Now().Add(-15 * time.Second)
	var available roaring.Bitmap
	full := false
	for c := range t.conns {
		if c.lastPayload.After(cutoff) {
			out.RecentPeers++
		}
		switch c.Discovery {
		case PeerSourceTracker:
			out.Trackers++
		case PeerSourceDhtGetPeers, PeerSourceDhtAnnouncePeer:
			out.DHT++
		case PeerSourcePex:
			out.PEX++
		}
		if !full && t.haveInfo() {
			if all, known := c.peerHasAllPieces(); known && all {
				full = true
			} else {
				available.Or(c.peerPieces())
			}
		}
	}
	if t.haveInfo() && t.numPieces() > 0 {
		if full {
			out.Available = int(t.numPieces())
		} else {
			out.Available = int(available.Rank(uint32(t.numPieces() - 1)))
			out.Uncovered = int(t._pendingPieces.GetCardinality() - available.AndCardinality(&t._pendingPieces.Bitmap))
		}
	}
	return
}

// SuspendIdlePayload atomically checks for an empty swarm and closes the
// request gate. Leave the selection, tracker state and peer discovery intact.
func (t *Torrent) SuspendIdlePayload() bool {
	t.cl.lock()
	defer t.cl.unlock()
	if !t.haveInfo() || !t.needData() || t.dataDownloadDisallowed.Bool() ||
		!t.networkingEnabled.Bool() || len(t.conns) != 0 || len(t.webSeeds) != 0 ||
		t.lastSourceRetry != nil || t.activePieceHashes != 0 || !t.piecesQueuedForHash.IsEmpty() ||
		(!t.lastPayload.IsZero() && time.Since(t.lastPayload) < time.Minute) {
		return false
	}
	if rl := t.cl.config.DownloadRateLimiter; rl != nil && rl.Tokens() <= 0 {
		return false
	}
	if !t.lastPayload.IsZero() {
		for i := range t.pieces {
			if t.piece(i).pendingWritesCount() != 0 {
				return false
			}
		}
	}
	t.disallowDataDownloadLocked()
	t.idlePayload = true
	return true
}

// IdlePayloadReady is deliberately independent of the per-piece stats.
func (t *Torrent) IdlePayloadReady() bool {
	t.cl.rLock()
	defer t.cl.rUnlock()
	return !t.idlePayload || len(t.conns) > 0 || len(t.webSeeds) > 0 || t.closed.IsSet()
}
