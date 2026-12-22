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
	if t.lastSourceRetry != nil || !t.canRetryLastSource(p) || time.Since(t.lastSourceRetryAt) < retryCooldown {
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
const (
	quietSourceInterval = 45 * time.Second
	fastSourceInterval  = 20 * time.Second
	retryCooldown       = 30 * time.Second
)

// Only a sufficiently fast source with several unanswered requests can use
// the shorter silence window. Measure before the gap, not across the outage.
func (c *PeerConn) quietWindow() time.Duration {
	if !c.completedHandshake.IsZero() && c.requestState.Requests != nil &&
		c.requestState.Requests.GetCardinality() >= 4 {
		useful := c._stats.BytesReadUsefulData.Int64()
		elapsed := c.lastPayload.Sub(c.completedHandshake)
		if useful >= 512<<10 && elapsed > 0 && float64(useful)/elapsed.Seconds() >= 128<<10 {
			return fastSourceInterval
		}
	}
	return quietSourceInterval
}

func (c *PeerConn) quietSourceStalled(now time.Time) bool {
	window := c.quietWindow()
	t := c.t
	// Do not drop our only usable session if retryLastSource would reject it.
	return now.Sub(t.lastSourceRetryAt) >= retryCooldown && t.lastSourceRetry == nil &&
		c.retryable && c.sourceGeneration == t.trackerGeneration && !c.closed.IsSet() &&
		!c.peerChoking && c.requestState.Requests != nil && !c.requestState.Requests.IsEmpty() &&
		c.requestState.Cancelled.IsEmpty() && !c.lastPayload.IsZero() &&
		now.Sub(c.lastPayload) >= window && now.Sub(c.lastMessageReceived) >= window &&
		now.Sub(c.lastRequestUpdate) >= window && now.Sub(c.lastChunkSent) >= window &&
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
		c.quietTimer.Reset(max(5*time.Second, c.quietWindow()-now.Sub(latest)))
	}
	c.quietTimer = time.AfterFunc(fastSourceInterval, check)
}
