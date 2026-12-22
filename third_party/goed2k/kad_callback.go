package goed2k

import (
	"bytes"
	"math/bits"
	"net"
	"time"

	"github.com/monkeyWie/goed2k/protocol"
	"github.com/monkeyWie/goed2k/protocol/kad"
)

// Source types 3/5 provide a Kad buddy. Type 6 provides a UDP callback
// endpoint. Neither is an ordinary TCP source.
type kadCallbackHint struct {
	user, buddy protocol.Hash
	dest        protocol.Endpoint
	direct      bool
}
type kadCallbackAttempt struct {
	transfer   *Transfer
	generation uint64
	hint       kadCallbackHint
	expires    time.Time
}
type kadCallbackState struct {
	active   map[protocol.Hash]kadCallbackAttempt
	cooldown map[protocol.Hash]time.Time
	next     time.Time
}

func callbackHint(e kad.SearchEntry) (h kadCallbackHint, ok bool) {
	kind, _ := e.UIntTag(kad.TagSourceType)
	flags, _ := e.UIntTag(kad.TagEncryption)
	if e.ID.Hash.IsZero() || flags&4 != 0 {
		return h, false
	}
	h.user = e.ID.Hash
	addr, port := kad.TagServerIP, kad.TagServerPort
	switch kind {
	case 3, 5:
		raw, _ := e.StringTag(kad.TagBuddyHash)
		id, err := protocol.HashFromString(raw)
		if err != nil || id.IsZero() {
			return h, false
		}
		h.buddy = id
	case 6:
		if flags&8 == 0 {
			return h, false
		}
		h.direct = true
		addr, port = kad.TagSourceIP, kad.TagSourceUPort
	default:
		return h, false
	}
	ip, _ := e.UIntTag(addr)
	udp, _ := e.UIntTag(port)
	if ip == 0 || ip > 0xffffffff || udp == 0 || udp > 65535 {
		return h, false
	}
	h.dest = protocol.NewEndpoint(int32(bits.ReverseBytes32(uint32(ip))), int(udp))
	return h, true
}

func (h kadCallbackHint) packet(file, user protocol.Hash, port uint16) []byte {
	var b bytes.Buffer
	if h.direct {
		b.WriteByte(protocol.EMuleProt)
		b.WriteByte(0x95)
		protocol.WriteUInt16(&b, port)
		protocol.WriteHash(&b, user)
		b.WriteByte(0)
	} else {
		b.WriteByte(kad.ProtocolHeader)
		b.WriteByte(kad.CallbackReqOp)
		kad.NewID(h.buddy).Put(&b)
		kad.NewID(file).Put(&b)
		protocol.WriteUInt16(&b, port)
	}
	return b.Bytes()
}
func (s *Session) reachableForCallbacks() bool {
	if s.GetListenPort() <= 0 {
		return false
	}
	for _, sc := range s.activeServerConnections() {
		if sc.currentLogin() && !IsLowID(sc.clientID) {
			return true
		}
	}
	return false
}

func (s *Session) expireKadCallbacks(now time.Time) {
	for user, a := range s.kadCallbacks.active {
		live := a.generation == a.transfer.callback.generation && a.transfer.canDiscover()
		if live && now.Before(a.expires) {
			continue
		}
		delete(s.kadCallbacks.active, user)
		if live {
			a.transfer.callback.failed++
		}
	}
	for user, until := range s.kadCallbacks.cooldown {
		if !now.Before(until) {
			delete(s.kadCallbacks.cooldown, user)
		}
	}
}

func (s *Session) offerKadCallback(t *Transfer, h kadCallbackHint, now time.Time) {
	if !t.canDiscover() || h.user == s.GetUserAgent() || !s.sourceEndpointOK(h.dest, protocol.Endpoint{}) {
		return
	}
	t.callback.offered++
	if !s.reachableForCallbacks() {
		t.callback.blocked++
		return
	}
	state := &s.kadCallbacks
	if now.Before(state.next) || now.Before(state.cooldown[h.user]) || len(state.active) >= 4 || !t.hasCallbackCapacity(now) {
		return
	}
	tracker := s.dhtTracker
	if tracker == nil || tracker.conn == nil {
		return
	}
	addr, err := h.dest.ToTCPAddr()
	if err != nil {
		return
	}
	packet := h.packet(t.hash, s.GetUserAgent(), uint16(s.GetListenPort()))
	if _, err = tracker.conn.WriteToUDP(packet, &net.UDPAddr{IP: addr.IP, Port: addr.Port}); err != nil {
		return
	}
	if state.active == nil {
		state.active = make(map[protocol.Hash]kadCallbackAttempt)
		state.cooldown = make(map[protocol.Hash]time.Time)
	}
	state.active[h.user] = kadCallbackAttempt{t, t.callback.generation, h, now.Add(45 * time.Second)}
	state.cooldown[h.user] = now.Add(3 * time.Minute)
	state.next = now.Add(2 * time.Second)
	t.callback.requested++
	t.callback.kad++
}

func (p *PeerConnection) matchKadCallback(user protocol.Hash, now time.Time) bool {
	s := p.session
	a, ok := s.kadCallbacks.active[user]
	if !ok || !now.Before(a.expires) || a.generation != a.transfer.callback.generation || !a.transfer.canDiscover() ||
		a.hint.direct && p.endpoint.IP() != a.hint.dest.IP() {
		return false
	}
	if !p.attachCallback(a.transfer) {
		return false
	}
	delete(s.kadCallbacks.active, user)
	return true
}
