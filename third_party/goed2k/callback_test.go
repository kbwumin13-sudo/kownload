package goed2k

import (
	"net"
	"testing"
	"time"

	"github.com/monkeyWie/goed2k/protocol"
	cp "github.com/monkeyWie/goed2k/protocol/client"
	"github.com/monkeyWie/goed2k/protocol/kad"
	serverproto "github.com/monkeyWie/goed2k/protocol/server"
)

func stubLogin(s *Session, id int32) *ServerConnection {
	sc := NewServerConnection("one", &net.TCPAddr{IP: net.IPv4(192, 0, 2, 17), Port: 4661}, s)
	sc.clientID = id
	sc.handshakeCompleted = true
	s.serverConnections[sc.identifier] = sc
	return sc
}

func TestLowIDCallbackRequiresCurrentTicket(t *testing.T) {
	for _, mode := range []string{"ok", "both-low", "expired", "paused", "relogin", "failed", "wrong-id", "wrong-server", "unsent", "duplicate"} {
		t.Run(mode, func(t *testing.T) {
			s, tr := testDownload(t)
			sc := stubLogin(s, 1<<25)
			if mode == "both-low" {
				sc.clientID = 77
			}
			now := time.Now()
			low := protocol.NewEndpoint(42, 4662)
			sc.offerCallback(tr, low, now)
			if mode == "both-low" {
				if tr.callback.blocked != 1 || sc.callback.pending != nil {
					t.Fatal("attempted low-low connection")
				}
				return
			}
			if mode != "unsent" {
				sc.flushCallback(now)
			}
			if mode == "expired" {
				sc.expireCallback(now.Add(time.Minute), false)
			}
			if mode == "paused" {
				tr.PauseWithDisconnect()
				tr.ResumeWithState()
			}
			if mode == "relogin" {
				stubLogin(s, 1<<26)
			}
			if mode == "failed" {
				sc.expireCallback(now, true)
			}
			h := cp.Hello{HelloAnswer: cp.HelloAnswer{Point: low, ServerPoint: sc.serverPoint(), Hash: protocol.LibED2K}}
			if mode == "wrong-id" {
				h.Point.SetIP(45)
			}
			if mode == "wrong-server" {
				h.ServerPoint.SetPort(4000)
			}
			c := NewPeerConnection(s, protocol.NewEndpoint(1<<26, 32455), nil, nil)
			c.inboundSocket = true
			c.matchCallback(&h)
			if mode == "ok" || mode == "duplicate" {
				if c.transfer != tr || len(c.outgoing) != 1 || tr.callback.matched != 1 || tr.callback.requested != 1 {
					t.Fatal("no binding")
				}
				c2 := NewPeerConnection(s, protocol.NewEndpoint(1<<26, 34444), nil, nil)
				c2.inboundSocket = true
				c2.matchCallback(&h)
				sc.offerCallback(tr, low, now.Add(11*time.Second))
				if c2.transfer != nil || sc.callback.pending != nil || len(tr.ResumeData().Peers) != 0 {
					t.Fatal("replayed or persisted transient low ID")
				}
			} else if c.transfer != nil || len(c.outgoing) != 0 {
				t.Fatal("stale callback bound")
			}
		})
	}
}

func TestKadCallbackTypesAndIdentity(t *testing.T) {
	entry := kad.SearchEntry{ID: kad.NewID(protocol.EMule), Tags: []kad.Tag{{ID: kad.TagSourceType, UInt64: 6}, {ID: kad.TagSourceIP, UInt64: 0xc000022a}, {ID: kad.TagSourceUPort, UInt64: 4672}, {ID: kad.TagEncryption, UInt64: 8}}}
	hint, ok := callbackHint(entry)
	if !ok || !hint.direct || hint.dest.String() != "192.0.2.42:4672" {
		t.Fatal(hint)
	}
	raw := hint.packet(protocol.Terminal, protocol.LibED2K, 4662)
	if len(raw) != 21 || raw[0] != 0xc5 || raw[1] != 0x95 || raw[2] != 54 || raw[3] != 18 {
		t.Fatal(raw)
	}
	entry.Tags[3].UInt64 = 12
	if _, ok = callbackHint(entry); ok {
		t.Fatal("encryption required")
	}
	entry.Tags = []kad.Tag{{ID: kad.TagSourceType, UInt64: 3}, {ID: kad.TagServerIP, UInt64: 0xc000022a}, {ID: kad.TagServerPort, UInt64: 4672}, {ID: kad.TagBuddyHash, String: protocol.LibED2K.String()}}
	relay, ok := callbackHint(entry)
	if !ok || relay.direct {
		t.Fatal(relay)
	}
	raw = relay.packet(protocol.Terminal, protocol.EMule, 4662)
	if len(raw) != 36 || raw[0] != 0xe4 || raw[1] != 0x52 {
		t.Fatal(raw)
	}
	s, tr := testDownload(t)
	s.kadCallbacks.active = map[protocol.Hash]kadCallbackAttempt{hint.user: {transfer: tr, hint: hint, expires: time.Now().Add(time.Minute)}}
	c := NewPeerConnection(s, protocol.NewEndpoint(1234, 4662), nil, nil)
	c.inboundSocket = true
	if c.matchKadCallback(hint.user, time.Now()) {
		t.Fatal("mismatched IP")
	}
	c.endpoint = hint.dest
	if !c.matchKadCallback(hint.user, time.Now()) || c.transfer != tr || len(s.kadCallbacks.active) != 0 {
		t.Fatal("missing Kad callback")
	}
}

func TestExchangeBoundedAndScoped(t *testing.T) {
	s, tr := testDownload(t)
	ep, _ := protocol.EndpointFromString("192.0.2.42", 4662)
	c := NewPeerConnection(s, ep, tr, &Peer{Endpoint: ep, Connectable: true})
	c.remoteHash = protocol.LibED2K
	c.readCapabilities(&cp.HelloAnswer{Properties: protocol.TagList{protocol.NewUInt32Tag(0xfe, 1<<10)}})
	now := time.Now()
	c.requestSources(now)
	c.requestSources(now)
	if len(c.outgoing) != 1 || c.outgoing[0].data[5] != 0x83 {
		t.Fatal("bad negotiation or duplicate")
	}
	good, _ := protocol.EndpointFromString("198.51.100.9", 4662)
	local, _ := protocol.EndpointFromString("127.0.0.1", 4662)
	encrypted, _ := protocol.EndpointFromString("192.0.2.54", 4662)
	x := &cp.Exchange{File: protocol.Terminal, Opcode: cp.AnswerSources2, Version: 4}
	if err := x.SetSources([]cp.Source{{Point: good}, {Point: good}, {Point: ep}, {Point: local}, {Point: encrypted, Options: 4}}); err != nil {
		t.Fatal(err)
	}
	c.handleExchange(x, now)
	if tr.policy.Size() != 0 {
		t.Fatal("wrong hash accepted")
	}
	x.File = tr.hash
	c.handleExchange(x, now)
	c.handleExchange(x, now)
	if tr.policy.Size() != 1 || tr.policy.Get(good) == nil || tr.exchange.replies != 1 {
		t.Fatal("unexpected source", tr.policy.Size())
	}
	c.requestSources(now.Add(time.Second))
	if tr.exchange.requests != 1 {
		t.Fatal("did not back off")
	}
}

func TestQueueRejoinBoundToServerAndPeer(t *testing.T) {
	s, tr := testDownload(t)
	s.asyncDial = true
	sc := stubLogin(s, 77)
	l, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	ep := protocol.EndpointFromInet(l.Addr().(*net.TCPAddr))
	if err := tr.AddPeer(ep, int(PeerServer)); err != nil {
		t.Fatal(err)
	}
	peer := tr.policy.Get(ep)
	c := NewPeerConnection(s, ep, tr, peer)
	h := c.PrepareHelloAnswer()
	if h.Point.IP() != 77 || h.ServerPoint != sc.serverPoint() {
		t.Fatal("unusable server hint")
	}
	c.remoteHash = protocol.LibED2K
	c.SendStartUpload(tr.hash)
	if peer.slot == nil {
		t.Fatal("slot was not retained")
	}
	now := time.Now()
	msg := &serverproto.CallbackRequestIncoming{Point: ep, Hash: protocol.Terminal}
	sc.reverseCallback(msg, now)
	if peer.Connection != nil {
		t.Fatal("unrelated user activated transfer")
	}
	msg.Hash = c.remoteHash
	sc.reverseCallback(msg, now)
	joined, ok := peer.Connection.(*PeerConnection)
	if !ok || joined.transfer != tr || joined.expectedPeer != c.remoteHash {
		t.Fatal("queue rejoin failed")
	}
	defer joined.Close(TransferPaused)
	joined.HandleHelloAnswer(&cp.HelloAnswer{Hash: protocol.Terminal})
	if !joined.IsDisconnecting() || len(joined.outgoing) != 0 {
		t.Fatal("unverified handshake accepted")
	}
}

func TestExchangeReplyOnlyIncludesActiveFileSources(t *testing.T) {
	s, tr := testDownload(t)
	makePeer := func(ip string, user protocol.Hash, contributed bool) *PeerConnection {
		ep, _ := protocol.EndpointFromString(ip, 4662)
		c := NewPeerConnection(s, ep, tr, &Peer{Endpoint: ep, Connectable: true})
		c.remoteHash = user
		c.receivedBlock = contributed
		tr.connections = append(tr.connections, c)
		return c
	}
	asker := makePeer("192.0.2.1", protocol.LibED2K, false)
	asker.remotePeerInfo.Misc2.SetSourceExt2()
	supplied := makePeer("192.0.2.2", protocol.Terminal, true)
	makePeer("192.0.2.3", protocol.EMule, false)
	makePeer("10.0.0.1", protocol.EMule, true)
	req := &cp.Exchange{Opcode: cp.RequestSources2, Version: 4, File: tr.hash}
	now := time.Now()
	asker.handleExchange(req, now)
	asker.handleExchange(req, now)
	if len(asker.outgoing) != 1 {
		t.Fatal("unbounded exchange replies")
	}
	_, packet, err := asker.combiner.UnpackFrame(asker.outgoing[0].data)
	if err != nil {
		t.Fatal(err)
	}
	got, err := packet.(*cp.Exchange).Sources(4)
	if err != nil || len(got) != 1 || got[0].Point != supplied.endpoint {
		t.Fatal("unexpected reply", got, err)
	}
}

func TestQueuedPeersStillAllowAnAlternateCallback(t *testing.T) {
	s, tr := testDownload(t)
	sc := stubLogin(s, 1<<25)
	now := time.Now()
	for i := 0; i < 4; i++ {
		c := NewPeerConnection(s, protocol.NewEndpoint(1<<26, 4662+i), tr, nil)
		c.waitingSlot = true
		c.remoteQueueRank = i + 1
		tr.connections = append(tr.connections, c)
	}
	sc.offerCallback(tr, protocol.NewEndpoint(71, 4662), now)
	if sc.callback.pending == nil {
		t.Fatal("four queued peers prevented the only low ID source from calling back")
	}
	sc.expireCallback(now, true)
	for _, c := range tr.connections {
		c.waitingSlot = false
		c.remoteQueueRank = 0
		c.lastPayload = CurrentTime()
	}
	sc.offerCallback(tr, protocol.NewEndpoint(72, 4662), now.Add(time.Minute))
	if sc.callback.pending != nil {
		t.Fatal("additional callback while four peers supply payload")
	}
}

func TestCallbackCapacityCountsCurrentRequestsAndSessionLimit(t *testing.T) {
	s, tr := testDownload(t)
	sc := stubLogin(s, 1<<25)
	now := time.Now()
	sc.offerCallback(tr, protocol.NewEndpoint(71, 4662), now)
	s.kadCallbacks.active = map[protocol.Hash]kadCallbackAttempt{}
	for _, user := range []protocol.Hash{protocol.EMule, protocol.LibED2K, protocol.Terminal} {
		s.kadCallbacks.active[user] = kadCallbackAttempt{transfer: tr, expires: now.Add(time.Minute)}
	}
	if tr.hasCallbackCapacity(now) {
		t.Fatal("server and Kad callbacks exceeded joint limit")
	}
	if !tr.hasCallbackCapacity(now.Add(2 * time.Minute)) {
		t.Fatal("expired requests consumed a slot")
	}
	s.settings.SessionConnectionsLimit = 1
	s.connections = append(s.connections, NewPeerConnection(s, protocol.NewEndpoint(1<<26, 4662), tr, nil))
	if tr.hasCallbackCapacity(now.Add(2 * time.Minute)) {
		t.Fatal("session limit ignored")
	}
}
