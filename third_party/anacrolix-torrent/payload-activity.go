package torrent

import (
	"time"

	"github.com/RoaringBitmap/roaring/v2"
)

// PayloadActivity is a native swarm snapshot. No peer identifiers or addresses
// leave the client. Counters cover this torrent lifetime, including web seeds.
type PayloadActivity struct {
	RecentPeers          int
	ExtraDHTLookups      int
	Trackers, DHT, PEX   int
	Available, Uncovered int
	Retrying             bool
	LastPayload          time.Time
	RedundantBytes       int64
}

func (t *Torrent) PayloadActivity() (out PayloadActivity) {
	t.cl.rLock()
	defer t.cl.rUnlock()
	out.ExtraDHTLookups = t.extraDHTLookups
	out.Retrying = t.lastSourceRetry != nil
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
