package torrent

import "time"

// Called with the client lock held. Requeue only a previously productive
// outbound address when the swarm has drained. Never change the route or
// assume that another source with the same peer ID is interchangeable.
func (t *Torrent) canRetryLastSource(p PeerInfo) bool {
	return !t.closed.IsSet() && !t.dataDownloadDisallowed.Bool() &&
		t.haveInfo() && t.needData() && len(t.conns) == 0 && len(t.halfOpen) == 0 &&
		t.peers.Len() == 0 && !t.hasActiveWebseedRequests() &&
		(!t.isPrivate() || p.Source == PeerSourceTracker && len(t.announceList) == 1 && len(t.announceList[0]) == 1)
}

func (t *Torrent) retryLastSource(p PeerInfo) {
	if t.lastSourceRetry != nil || !t.canRetryLastSource(p) || time.Since(t.lastSourceRetryAt) < 30*time.Second {
		return
	}
	var timer *time.Timer
	timer = time.AfterFunc(3*time.Second, func() {
		t.cl.lock()
		defer t.cl.unlock()
		if timer != t.lastSourceRetry {
			return
		}
		t.lastSourceRetry = nil
		if !t.canRetryLastSource(p) {
			return
		}
		t.lastSourceRetryAt = time.Now()
		t.addPeers([]PeerInfo{p})
	})
	t.lastSourceRetry = timer
}

func (t *Torrent) cancelLastSourceRetry() {
	if t.lastSourceRetry != nil {
		t.lastSourceRetry.Stop()
		t.lastSourceRetry = nil
	}
}
