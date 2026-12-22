package goed2k

import (
	"net"
	"net/netip"
	"time"

	"github.com/monkeyWie/goed2k/protocol"
	cp "github.com/monkeyWie/goed2k/protocol/client"
)

type exchangeState struct {
	requests, replies, added int
	next                     map[protocol.Endpoint]time.Time
	round                    time.Time
	sent                     int
}
type peerExchange struct {
	version             byte
	opcode              byte
	requested, answered time.Time
	file                protocol.Hash
}

func (p *PeerConnection) readCapabilities(hello *cp.HelloAnswer) {
	p.remotePeerInfo.Point = hello.Point
	for _, tag := range hello.Properties {
		switch tag.ID {
		case 0xfa:
			p.remotePeerInfo.Misc1.Assign(int(tag.UInt32))
		case 0xfe:
			p.remotePeerInfo.Misc2.Assign(int(tag.UInt32))
		}
	}
}

func (p *PeerConnection) requestSources(now time.Time) {
	t := p.transfer
	if t == nil || !t.canDiscover() || p.IsDisconnecting() || p.remoteHash.IsZero() || p.remoteHash == p.session.GetUserAgent() || p.peerInfo == nil {
		return
	}
	if t.policy.Size() >= MaxPeerListSize || (t.ActiveConnections() > 8 && t.policy.NumConnectCandidates() > 8) {
		return
	}
	ext := p.remotePeerInfo.Misc2.SupportSourceExt2()
	v := byte(min(3, p.remotePeerInfo.Misc1.SourceExchange1Ver))
	op, expected, name := byte(cp.RequestSources), byte(cp.AnswerSources), "client.RequestSources"
	if ext {
		v = cp.MaxExchangeVersion
		op, expected, name = cp.RequestSources2, cp.AnswerSources2, "client.RequestSources2"
	}
	if v == 0 {
		return
	}
	state := &t.exchange
	if now.Before(state.next[p.endpoint]) {
		return
	}
	if !now.Before(state.round) {
		state.round = now.Add(time.Minute)
		state.sent = 0
	}
	if state.sent >= 4 {
		return
	}
	raw, err := p.combiner.Pack(name, &cp.Exchange{Opcode: op, Version: v, File: t.hash})
	if err != nil {
		return
	}
	if state.next == nil {
		state.next = make(map[protocol.Endpoint]time.Time)
	}
	for ep, expiry := range state.next {
		if !now.Before(expiry) {
			delete(state.next, ep)
		}
	}
	state.next[p.endpoint] = now.Add(10 * time.Minute)
	state.requests++
	state.sent++
	p.exchange.version = v
	p.exchange.opcode = expected
	p.exchange.file = t.hash
	p.exchange.requested = now
	p.QueuePacket(raw)
}

// An ED2K peer is not authority to connect to a local service. The only
// exception is a private address explicitly configured as a LAN server,
// already connected, and also the address of the introducing peer.
func (s *Session) sourceEndpointOK(ep, via protocol.Endpoint) bool {
	if !ep.Defined() || ep.Port() < 1 || ep.Port() > 65535 {
		return false
	}
	ip := netip.AddrFrom4([4]byte{byte(ep.IP()), byte(ep.IP() >> 8), byte(ep.IP() >> 16), byte(ep.IP() >> 24)})
	if !ip.IsGlobalUnicast() || ip.As4()[0] == 0 || ip.As4()[0] >= 224 || ip.As4()[3] == 255 {
		return false
	}
	if ip.IsPrivate() {
		if via.IP() != ep.IP() {
			return false
		}
		for _, sc := range s.activeServerConnections() {
			if sc != nil && sc.handshakeCompleted && !sc.IsDisconnecting() && sc.address != nil && sc.address.IP.Equal(net.IP(ip.AsSlice())) {
				return true
			}
		}
		return false
	}
	if ep.Port() == s.GetListenPort() && ep.IP() == s.GetClientID() {
		return false
	}
	return true
}

func (t *Transfer) canDiscover() bool {
	return !t.IsPaused() && !t.IsAborted() && !t.IsFinished() && t.session.LookupTransfer(t.hash) == t
}

func (p *PeerConnection) handleExchange(x *cp.Exchange, now time.Time) {
	t := p.transfer
	if t == nil || p.IsDisconnecting() || x.File != t.hash || !t.canDiscover() {
		return
	}
	if !x.Answer() {
		p.replySources(x, now)
		return
	}
	e := &p.exchange
	if e.opcode != x.Opcode || e.file != x.File || e.requested.IsZero() || now.Sub(e.requested) > 90*time.Second {
		return
	}
	entries, err := x.Sources(e.version)
	if err != nil {
		return
	}
	e.opcode = 0
	t.exchange.replies++
	added := 0
	for _, src := range entries {
		if added >= 16 || t.policy.Size() >= MaxPeerListSize {
			break
		}
		if src.LowID || src.Options&4 != 0 || src.Hash == p.session.GetUserAgent() || (!src.Hash.IsZero() && src.Hash == p.remoteHash) ||
			src.Point == p.endpoint || !p.session.sourceEndpointOK(src.Point, p.endpoint) {
			continue
		}
		fresh := t.policy.Get(src.Point) == nil
		if t.AddPeer(src.Point, int(PeerExchange)) == nil && fresh {
			added++
			t.exchange.added++
		}
	}
}

func (p *PeerConnection) replySources(x *cp.Exchange, now time.Time) {
	if now.Before(p.exchange.answered.Add(10*time.Minute)) || p.remoteHash.IsZero() {
		return
	}
	version := byte(min(3, p.remotePeerInfo.Misc1.SourceExchange1Ver))
	op, name := byte(cp.AnswerSources), "client.AnswerSources"
	if x.Extended() {
		if !p.remotePeerInfo.Misc2.SupportSourceExt2() {
			return
		}
		version = min(x.Version, byte(cp.MaxExchangeVersion))
		op, name = cp.AnswerSources2, "client.AnswerSources2"
	}
	if version == 0 {
		return
	}
	// Only share confirmed, publicly reachable sources of this exact file.
	// Never forward resume hints, local addresses or other tasks' peers.
	var entries []cp.Source
	for _, c := range p.transfer.connections {
		if c == p || c == nil || c.IsDisconnecting() || !c.receivedBlock || c.remoteHash.IsZero() || c.remoteHash == p.remoteHash ||
			c.peerInfo == nil || !c.peerInfo.Connectable || c.peerInfo.SourceFlag&int(PeerIncoming) != 0 ||
			!p.session.sourceEndpointOK(c.endpoint, protocol.Endpoint{}) {
			continue
		}
		entries = append(entries, cp.Source{Point: c.endpoint, Hash: c.remoteHash})
		if len(entries) == 16 {
			break
		}
	}
	reply := &cp.Exchange{File: x.File, Opcode: op, Version: version}
	if reply.SetSources(entries) != nil {
		return
	}
	if raw, err := p.combiner.Pack(name, reply); err == nil {
		p.exchange.answered = now
		p.QueuePacket(raw)
	}
}
