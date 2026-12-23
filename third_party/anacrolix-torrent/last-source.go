package torrent

import "time"

// An explicit empty bitfield is different from a handshake where the peer
// has not advertised its pieces yet. Re-evaluate on every scheduling decision
// so that HAVE or unchoke immediately restores normal swarm behaviour.
// Limit scans to small swarms on the request hot path.
func (t *Torrent) onlyEmptyPeersExcept(supplier *PeerConn) bool {
	if len(t.conns) > 4 {
		return false
	}
	for c := range t.conns {
		if c == supplier {
			continue
		}
		if !c.peerChoking || c.peerMinPieces == 0 || c.peerSentHaveAll || !c._peerPieces.IsEmpty() ||
			c.requestState.Requests == nil || !c.requestState.Requests.IsEmpty() || !c.requestState.Cancelled.IsEmpty() {
			return false
		}
	}
	return true
}

// Called with the client lock held. Requeue only a previously productive
// outbound address when the swarm has drained. Never change the route or
// assume that another source with the same peer ID is interchangeable.
func (t *Torrent) canRetryLastSource(p PeerInfo) bool {
	return !t.closed.IsSet() && !t.dataDownloadDisallowed.Bool() &&
		t.haveInfo() && t.needData() && (len(t.conns) == 0 || !t.isPrivate() && t.wantOutgoingConns() && t.onlyEmptyPeersExcept(nil)) &&
		len(t.halfOpen) == 0 &&
		t.peers.Len() == 0 && !t.hasActiveWebseedRequests() &&
		(!t.isPrivate() || p.Source == PeerSourceTracker && len(t.announceList) == 1 && len(t.announceList[0]) == 1)
}

// A brief reconnect is worth trying for a proven supplier. Keep a second,
// delayed chance if the peer was still offline. A second productive loss
// during cooldown must not be forgotten until the next tracker announce.
func (t *Torrent) retryProductiveSource(p PeerInfo, useful int64) {
	if t.lastSourceRetry != nil || !t.canRetryLastSource(p) {
		return
	}
	remaining := retryCooldown - time.Since(t.lastSourceRetryAt)
	if useful < 512<<10 {
		if remaining <= 0 {
			t.scheduleSourceRetry(p, 3*time.Second, false)
		}
		return
	}
	if remaining > 0 {
		t.scheduleSourceRetry(p, max(remaining, time.Second), false)
		return
	}
	t.scheduleSourceRetry(p, 750*time.Millisecond, true)
}

func (t *Torrent) scheduleSourceRetry(p PeerInfo, delay time.Duration, fallback bool) {
	var timer *time.Timer
	generation := t.trackerGeneration
	timer = time.AfterFunc(delay, func() {
		t.cl.lock()
		defer t.cl.unlock()
		if timer != t.lastSourceRetry {
			return
		}
		t.lastSourceRetry = nil
		if generation != t.trackerGeneration || !t.canRetryLastSource(p) {
			return
		}
		t.lastSourceRetryAt = time.Now()
		t.addPeers([]PeerInfo{p})
		if fallback {
			t.scheduleSourceRetry(p, 3*time.Second, false)
		}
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

// Classify the source by its measured rate before the gap. Outstanding
// requests drain as the last blocks arrive, so their count at the moment
// of silence is a poor indicator of speed. The stall check separately
// requires a pending request and complete silence in both directions.
func (c *PeerConn) quietWindow() time.Duration {
	useful := c._stats.BytesReadUsefulData.Int64()
	elapsed := c.lastPayload.Sub(c.completedHandshake)
	if useful >= 512<<10 && elapsed > 0 && float64(useful)/elapsed.Seconds() >= 128<<10 {
		return fastSourceInterval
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
		// The first check is armed on the first block. A later block may
		// move the deadline by just one RTT. Wait that remainder exactly.
		// Poll only if another safety guard still prevents a reconnect.
		remaining := c.quietWindow() - now.Sub(latest)
		if remaining <= 0 {
			remaining = 5 * time.Second
		}
		c.quietTimer.Reset(remaining)
	}
	c.quietTimer = time.AfterFunc(fastSourceInterval, check)
}
