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

// A connection that disappears without a FIN can otherwise occupy the
// last slot indefinitely. Never interrupt a choked, recently responsive,
// rate-limited or sharing peer. The ordinary disconnect path owns retry.
const quietSourceInterval = 45 * time.Second

func (c *PeerConn) quietSourceStalled(now time.Time) bool {
	t := c.t
	return c.retryable && c.sourceGeneration == t.trackerGeneration && !c.closed.IsSet() &&
		!c.peerChoking && c.requestState.Requests != nil && !c.requestState.Requests.IsEmpty() &&
		c.requestState.Cancelled.IsEmpty() && !c.lastPayload.IsZero() &&
		now.Sub(c.lastPayload) >= quietSourceInterval && now.Sub(c.lastMessageReceived) >= quietSourceInterval &&
		now.Sub(c.lastRequestUpdate) >= quietSourceInterval && now.Sub(c.lastChunkSent) >= quietSourceInterval &&
		c._stats.PiecesDirtiedBad.Int64() == 0 && t.networkingEnabled.Bool() && !t.dataDownloadDisallowed.Bool() &&
		!t.closed.IsSet() && t.needData() && len(t.conns) == 1 && len(t.halfOpen) == 0 && t.peers.Len() == 0 &&
		!t.hasActiveWebseedRequests() && t.cl.config.DownloadRateLimiter == nil &&
		(!t.isPrivate() || c.Discovery == PeerSourceTracker && len(t.announceList) == 1 && len(t.announceList[0]) == 1)
}

func (c *PeerConn) watchQuietSource() {
	var check func()
	check = func() {
		c.cl.lock()
		defer c.cl.unlock()
		if c.closed.IsSet() || c.quietTimer == nil {
			return
		}
		now := time.Now()
		if c.quietSourceStalled(now) {
			c.close()
			return
		}
		latest := c.lastPayload
		if c.lastMessageReceived.After(latest) {
			latest = c.lastMessageReceived
		}
		if c.lastRequestUpdate.After(latest) {
			latest = c.lastRequestUpdate
		}
		c.quietTimer.Reset(max(5*time.Second, quietSourceInterval-now.Sub(latest)))
	}
	c.quietTimer = time.AfterFunc(quietSourceInterval, check)
}
