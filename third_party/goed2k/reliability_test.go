package goed2k

import (
	"bytes"
	"net"
	"testing"
	"time"

	"github.com/monkeyWie/goed2k/protocol"
	cp "github.com/monkeyWie/goed2k/protocol/client"
)

func testDownload(t *testing.T) (*Session, *Transfer) {
	t.Helper()
	s := NewSession(NewSettings())
	h, err := s.AddTransferParams(AddTransferParams{Hash: protocol.EMule, Size: PieceSize})
	if err != nil {
		t.Fatal(err)
	}
	return s, h.transfer
}
func TestSplitHeaderAndCoalescedFrames(t *testing.T) {
	combiner := cp.NewPacketCombiner()
	packet, err := combiner.Pack("client.QueueRanking", &cp.QueueRanking{Rank: 17})
	if err != nil {
		t.Fatal(err)
	}
	for split := 1; split < len(packet); split++ {
		c := NewConnection(nil)
		c.AppendIncoming(append(bytes.Clone(packet), packet[:split]...))
		_, v, e := c.DecodeFrames(&combiner)
		if e != nil || len(v) != 1 {
			t.Fatalf("first read %d: %v", split, e)
		}
		c.AppendIncoming(packet[split:])
		_, v, e = c.DecodeFrames(&combiner)
		if e != nil || len(v) != 1 || v[0].(*cp.QueueRanking).Rank != 17 {
			t.Fatalf("split %d: %v", split, e)
		}
	}
}
func TestDelayedUploadSlotAndSourceCadence(t *testing.T) {
	s, tr := testDownload(t)
	if tr.picker.BlocksInPiece(0) != int(BlocksPerPiece) {
		t.Fatal("full final piece truncated")
	}
	sc := NewServerConnection("local", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 4661}, s)
	sc.handshakeCompleted = true
	s.serverConnection = sc
	for range 100 {
		tr.SecondTick(nil, 100)
	}
	if len(sc.PendingPackets()) != 1 {
		t.Fatal("request storm", len(sc.PendingPackets()))
	}
	p := NewPeerConnection(s, protocol.NewEndpoint(123, 456), tr, nil)
	raw, _ := p.combiner.Pack("client.QueueRanking", &cp.QueueRanking{Rank: 3})
	p.AppendIncoming(raw)
	if err := p.ProcessIncoming(); err != nil || p.IsDisconnecting() || p.remoteQueueRank != 3 {
		t.Fatalf("rank lost: %v", err)
	}
	p.lastReceive = CurrentTime() - Seconds(15)
	p.SecondTick(100)
	if p.IsDisconnecting() {
		t.Fatal("gave up queue too early")
	}
	raw, _ = p.combiner.Pack("client.AcceptUpload", &cp.AcceptUpload{})
	p.AppendIncoming(raw)
	if err := p.ProcessIncoming(); err != nil || len(p.downloadQueue) != 3 || p.remoteQueueRank != 0 {
		t.Fatalf("didn't request payload: %v", err)
	}
}
func TestKadReplyBoundToOriginalAndStablePeer(t *testing.T) {
	s, tr := testDownload(t)
	ep := protocol.NewEndpoint(77, 4662)
	s.kadPeers <- kadPeerBatch{transfer: tr, endpoints: []protocol.Endpoint{ep, ep}}
	s.consumeKadPeers()
	peer := tr.policy.Get(ep)
	if peer == nil || tr.policy.Size() != 1 {
		t.Fatal("missing peer")
	}
	for i := 1; i <= 12; i++ {
		_ = tr.AddPeer(protocol.NewEndpoint(int32(i), 4662), int(PeerServer))
	}
	if tr.policy.Get(ep) != peer {
		t.Fatal("peer identity invalidated")
	}
	tr.pause = true
	s.kadPeers <- kadPeerBatch{transfer: tr, endpoints: []protocol.Endpoint{protocol.NewEndpoint(99, 1234)}}
	s.consumeKadPeers()
	if tr.policy.Size() != 13 {
		t.Fatal("late callback after pause")
	}
	tr.pause = false
	delete(s.transfers, tr.hash)
	s.kadPeers <- kadPeerBatch{transfer: tr, endpoints: []protocol.Endpoint{protocol.NewEndpoint(98, 1234)}}
	s.consumeKadPeers()
	if tr.policy.Size() != 13 {
		t.Fatal("late callback after removal")
	}
}
func TestTimedDialCannotAttachToClosedConnection(t *testing.T) {
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	c := NewConnection(nil)
	c.beginDial(listener.Addr().(*net.TCPAddr))
	d := c.dial
	c.Close(TransferPaused)
	select {
	case <-d.ctx.Done():
	case <-time.After(time.Second):
		t.Fatal("dial leaked")
	}
	if c.pollDial(func() { t.Fatal("late connection") }) {
		t.Fatal("closed dial reported ready")
	}
}

func TestConcurrentDiscoveryAndPause(t *testing.T) {
	cfg := NewSettings()
	cfg.ListenPort = 0
	cfg.UDPPort = 0
	cfg.EnableUPnP = false
	cfg.EnableDHT = false
	client := NewClient(cfg)
	if err := client.Start(); err != nil {
		t.Fatal(err)
	}
	defer client.Stop()
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	h, err := client.AddTransfer(AddTransferParams{Hash: protocol.EMule, Size: 4 << 20, FilePath: t.TempDir() + "/sample", Sources: []protocol.Endpoint{protocol.EndpointFromInet(listener.Addr().(*net.TCPAddr))}})
	if err != nil {
		t.Fatal(err)
	}
	listener.SetDeadline(time.Now().Add(3 * time.Second))
	peer, err := listener.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer peer.Close()
	for range 25 {
		_ = h.Discovery()
		_ = h.GetStatus()
		time.Sleep(10 * time.Millisecond)
	}
	h.Pause()
	if !h.IsPaused() {
		t.Fatal("pause lost")
	}
}

func TestProductiveRetryWithStaleSources(t *testing.T) {
	now := CurrentTime()
	for _, tc := range []struct {
		name  string
		other Peer
		retry bool
	}{
		{"cooldown", Peer{Connectable: true, FailCount: 1, LastConnected: now}, true},
		{"failed", Peer{Connectable: true, FailCount: 11}, true},
		{"ready", Peer{Connectable: true}, false},
		{"online", Peer{Connection: new(PeerConnection)}, false},
		{"due", Peer{Connectable: true, NextConnection: now + Seconds(3)}, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s, tr := testDownload(t)
			src := &Peer{Connectable: true}
			tr.policy.peers = []*Peer{src, &tc.other}
			c := NewPeerConnection(s, protocol.NewEndpoint(77, 4662), tr, src)
			c.failed = true
			c.receivedBlock = true
			c.Close(EndOfStream)
			tr.policy.ConnectionClosed(c, now)
			if tr.policy.readyToDial(*src, now+Seconds(3)-1) || tr.policy.readyToDial(*src, now+Seconds(3)) != tc.retry {
				t.Fatal("incorrect first retry", src)
			}
			src.NextConnection = 0 // Transfer.ConnectToPeer consumes the deadline.
			tr.policy.ConnectionClosed(c, now+Seconds(3))
			if src.NextConnection != 0 || tr.policy.readyToDial(*src, now+Seconds(6)) {
				t.Fatal("repeated failure bypassed backoff")
			}
		})
	}
}
