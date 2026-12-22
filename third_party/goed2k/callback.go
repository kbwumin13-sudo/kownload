package goed2k

import (
	"time"

	"github.com/monkeyWie/goed2k/protocol"
	cp "github.com/monkeyWie/goed2k/protocol/client"
	sp "github.com/monkeyWie/goed2k/protocol/server"
)

// Low IDs are local to one server login. Never persist them as TCP
// endpoints or match them across servers, transfers or resume generations.
type callbackStats struct {
	kad                                          int
	generation                                   uint64
	offered, blocked, requested, matched, failed int
}
type callbackTicket struct {
	sent       bool
	transfer   *Transfer
	generation uint64
	low        protocol.Endpoint
	expires    time.Time
}
type serverCallbacks struct {
	pending           *callbackTicket
	retry             map[int32]time.Time
	next, nextReverse time.Time
}

func (sc *ServerConnection) serverPoint() protocol.Endpoint {
	if sc == nil || sc.address == nil || sc.address.IP.To4() == nil {
		return protocol.Endpoint{}
	}
	return protocol.EndpointFromInet(sc.address)
}
func (sc *ServerConnection) currentLogin() bool {
	if sc == nil || sc.clientID == 0 || !sc.handshakeCompleted || sc.IsDisconnecting() {
		return false
	}
	s := sc.session
	s.mu.Lock()
	defer s.mu.Unlock()
	return !s.stopped && s.serverConnections[sc.identifier] == sc
}
func (p *PeerConnection) advertisedServer() protocol.Endpoint {
	if p.announcedLogin != nil {
		return p.announcedLogin.serverPoint()
	}
	return protocol.Endpoint{}
}
func (p *PeerConnection) advertisedID() int32 {
	if p.announcedLogin != nil {
		return p.announcedLogin.clientID
	}
	return p.session.GetClientID()
}
func (sc *ServerConnection) expireCallback(now time.Time, failed bool) {
	ticket := sc.callback.pending
	if ticket == nil {
		return
	}
	t := ticket.transfer
	if ticket.generation != t.callback.generation || !t.canDiscover() || !sc.currentLogin() {
		sc.callback.pending = nil
	} else if failed || !now.Before(ticket.expires) {
		t.callback.failed++
		sc.callback.pending = nil
	}
}

func (sc *ServerConnection) offerCallback(t *Transfer, low protocol.Endpoint, now time.Time) {
	if low.IP() == 0 || !IsLowID(low.IP()) || !sc.currentLogin() || !t.canDiscover() {
		return
	}
	t.callback.offered++
	if IsLowID(sc.clientID) || sc.session.GetListenPort() <= 0 {
		t.callback.blocked++
		return
	}
	sc.expireCallback(now, false)
	state := &sc.callback
	if state.pending != nil || now.Before(state.next) || now.Before(state.retry[low.IP()]) || !t.hasCallbackCapacity(now) {
		return
	}
	if state.retry == nil {
		state.retry = make(map[int32]time.Time)
	}
	for id, expiry := range state.retry {
		if !now.Before(expiry) {
			delete(state.retry, id)
		}
	}
	state.next = now.Add(10 * time.Second)
	state.retry[low.IP()] = now.Add(3 * time.Minute)
	state.pending = &callbackTicket{transfer: t, generation: t.callback.generation, low: low, expires: now.Add(45 * time.Second)}
}

// A callback can be invalidated by pause/removal while other control
// packets are queued. Revalidate at the point of sending, not just on receipt.
func (sc *ServerConnection) flushCallback(now time.Time) {
	sc.expireCallback(now, false)
	ticket := sc.callback.pending
	if ticket == nil || ticket.sent || len(sc.outgoing) != 0 {
		return
	}
	sc.SendCallbackRequest(ticket.low.IP())
	ticket.sent = true
	ticket.transfer.callback.requested++
}

// An incoming Hello alone is not a file request. Bind only the live ticket
// on the original server and request the same file from that socket.
func (p *PeerConnection) matchCallback(h *cp.Hello) {
	if !p.inboundSocket || p.transfer != nil || p.IsDisconnecting() || h.Hash.IsZero() || h.Hash == p.session.GetUserAgent() {
		return
	}
	if p.matchKadCallback(h.Hash, time.Now()) {
		return
	}
	if !h.ServerPoint.Defined() || !IsLowID(h.Point.IP()) || h.Point.IP() == 0 {
		return
	}
	for _, sc := range p.session.activeServerConnections() {
		if sc == nil || sc.serverPoint() != h.ServerPoint {
			continue
		}
		sc.expireCallback(time.Now(), false)
		req := sc.callback.pending
		if req == nil || !req.sent || req.low.IP() != h.Point.IP() || req.low.Port() != 0 && req.low.Port() != h.Point.Port() {
			continue
		}
		if p.attachCallback(req.transfer) {
			sc.callback.pending = nil
		}
		return
	}
}

func (p *PeerConnection) attachCallback(t *Transfer) bool {
	if len(p.session.snapshotConnections()) > p.session.settings.SessionConnectionsLimit {
		return false
	}
	if err := t.AttachIncomingPeer(p); err != nil {
		return false
	}
	t.callback.matched++
	if p.peerInfo != nil {
		p.peerInfo.SourceFlag |= int(PeerIncoming | PeerCallback)
	}
	p.SendFileRequest(t.hash)
	return true
}

// A remote queue may release its TCP connection before granting a slot.
// Remember only the login and peer that acknowledged the file.
type returnSlot struct {
	login      *ServerConnection
	localID    int32
	generation uint64
	hash       protocol.Hash
	until      time.Time
}

// A callback without a file hash must not activate an unrelated task.
// A matching queue can resume on a fresh socket. Other valid callers
// must request an already shared file before they are attached.
func (sc *ServerConnection) reverseCallback(msg *sp.CallbackRequestIncoming, now time.Time) {
	s := sc.session
	if !sc.currentLogin() || !IsLowID(sc.clientID) || now.Before(sc.callback.nextReverse) || msg.Options&4 != 0 {
		return
	}
	var active bool
	var selected *Transfer
	var peer *Peer
	for _, t := range s.snapshotTransfers() {
		if t.IsPaused() || t.IsAborted() {
			continue
		}
		if t.CanUpload() {
			active = true
		}
		source := t.policy.Get(msg.Point)
		if t.IsFinished() || source == nil || source.slot == nil || source.Connection != nil {
			continue
		}
		slot := source.slot
		if slot.login != sc || slot.localID != sc.clientID || slot.generation != t.callback.generation || !now.Before(slot.until) {
			continue
		}
		if !msg.Hash.IsZero() && msg.Hash != slot.hash {
			return
		}
		if selected != nil {
			return
		}
		selected, peer = t, source
	}
	if selected == nil && (!active || !s.sourceEndpointOK(msg.Point, protocol.Endpoint{})) {
		return
	}
	conns := s.snapshotConnections()
	if len(conns) >= s.settings.SessionConnectionsLimit {
		return
	}
	for _, c := range conns {
		if c != nil && !c.IsDisconnecting() && (c.endpoint == msg.Point || c.callbackServer != nil && c.transfer == nil) {
			return
		}
	}
	addr, err := msg.Point.ToTCPAddr()
	if err != nil {
		return
	}
	sc.callback.nextReverse = now.Add(30 * time.Second)
	if selected != nil {
		c, err := selected.ConnectToPeer(peer)
		if err == nil {
			c.callbackServer = sc
			c.expectedPeer = peer.slot.hash
			selected.callback.requested++
		}
		return
	}
	c := NewPeerConnection(s, msg.Point, nil, nil)
	c.callbackServer = sc
	c.expectedPeer = msg.Hash
	c.beginDial(addr)
	s.mu.Lock()
	s.connections = append(s.connections, c)
	s.mu.Unlock()
}

// A queue acknowledgement does not grant a download slot. Reserve the four
// useful-source opportunities for peers that can still supply data and for
// outstanding server/Kad callbacks. All sockets still count against the
// session limit, including those that are waiting in a remote queue.
func (t *Transfer) hasCallbackCapacity(now time.Time) bool {
	s := t.session
	if len(s.snapshotConnections()) >= s.settings.SessionConnectionsLimit {
		return false
	}
	busy := 0
	for _, p := range t.connections {
		if p != nil && p.dial == nil && !p.IsDisconnecting() && !p.waitingSlot && p.remoteQueueRank == 0 {
			busy++
		}
	}
	if busy >= 4 {
		return false
	}
	for _, sc := range s.activeServerConnections() {
		if sc == nil {
			continue
		}
		if a := sc.callback.pending; a != nil && a.transfer == t && a.generation == t.callback.generation && now.Before(a.expires) {
			busy++
		}
	}
	for _, a := range s.kadCallbacks.active {
		if a.transfer == t && a.generation == t.callback.generation && now.Before(a.expires) {
			busy++
		}
	}
	return busy < 4
}
