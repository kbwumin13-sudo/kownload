package goed2k

// Discovery distinguishes shared network health from per-transfer
// candidates. It never exposes peer or server addresses.
type Discovery struct {
	ExchangeAdded, AwaitingSlot int
	KadCallbacks                int
	ExchangeRequests            int
	ExchangeReplies             int
	ExchangeSources             int
	LowIDOffers                 int
	LowIDBlocked                int
	CallbackRequests            int
	CallbackMatched             int
	CallbackFailed              int
	CallbackPending             int
	KadReplies                  int
	ServersReady                int
	ServersKnown                int
	LowID                       bool
	KadLive                     int
	KadKnown                    int
	KadSearches                 int
	ServerSearches              int
	ServerReplies               int
	ServerSources               int
	KadSources                  int
	LinkSources                 int
	Dialing                     int
	Queued                      int
	BestRank                    int
	Supplying                   int
}

func (h TransferHandle) Discovery() (d Discovery) {
	if !h.IsValid() {
		return
	}
	s := h.ses
	s.runtimeMu.Lock()
	defer s.runtimeMu.Unlock()
	if s.dhtTracker != nil {
		state := s.dhtTracker.Status()
		d.KadReplies = state.MatchedReplies
		d.KadLive = state.LiveNodes
		d.KadKnown = state.KnownNodes
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	d.ServersKnown = len(s.configuredServers)
	high := false
	for _, sc := range s.serverConnections {
		if sc == nil || sc.IsDisconnecting() || !sc.IsHandshakeCompleted() {
			continue
		}
		d.ServersReady++
		if !IsLowID(sc.ClientID()) {
			high = true
		}
	}
	d.LowID = d.ServersReady > 0 && !high
	t := h.transfer
	d.KadCallbacks = t.callback.kad
	for _, cb := range s.kadCallbacks.active {
		if cb.transfer == t && cb.generation == t.callback.generation {
			d.CallbackPending++
		}
	}
	d.ExchangeRequests = t.exchange.requests
	d.ExchangeReplies = t.exchange.replies
	d.ExchangeAdded = t.exchange.added
	d.LowIDOffers = t.callback.offered
	d.LowIDBlocked = t.callback.blocked
	d.CallbackRequests = t.callback.requested
	d.CallbackMatched = t.callback.matched
	d.CallbackFailed = t.callback.failed
	for _, sc := range s.serverConnections {
		if sc != nil && sc.callback.pending != nil && sc.callback.pending.transfer == t && sc.callback.pending.generation == t.callback.generation {
			d.CallbackPending++
		}
	}
	d.ServerSearches = t.serverSearches
	d.ServerReplies = t.serverReplies
	d.KadSearches = t.kadSearches
	for _, p := range t.policy.peers {
		if p.SourceFlag&int(PeerServer) != 0 {
			d.ServerSources++
		}
		if p.SourceFlag&int(PeerDHT) != 0 {
			d.KadSources++
		}
		if p.SourceFlag&int(PeerExchange) != 0 {
			d.ExchangeSources++
		}
		if p.SourceFlag&int(PeerLink) != 0 {
			d.LinkSources++
		}
	}
	for _, p := range t.connections {
		if p == nil || p.IsDisconnecting() {
			continue
		}
		if p.dial != nil {
			d.Dialing++
			continue
		}
		if p.waitingSlot && p.remoteQueueRank == 0 {
			d.AwaitingSlot++
		}
		if p.remoteQueueRank > 0 {
			d.Queued++
			if d.BestRank == 0 || p.remoteQueueRank < d.BestRank {
				d.BestRank = p.remoteQueueRank
			}
		}
		if p.lastPayload > 0 && CurrentTime()-p.lastPayload < Seconds(15) {
			d.Supplying++
		}
	}
	return
}
