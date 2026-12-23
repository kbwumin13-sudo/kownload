package torrent

import (
	"net"
	"testing"
	"time"

	"github.com/anacrolix/dht/v2"
	"github.com/anacrolix/dht/v2/krpc"
	pp "github.com/anacrolix/torrent/peer_protocol"
)

type lookupStub struct {
	DhtServer
	calls  int
	stream chan dht.PeersValues
}

func (s *lookupStub) LookupTorrentPeers(_ [20]byte) (DhtAnnounce, error) {
	s.calls++
	return emptyTraversal{s.stream}, nil
}

type emptyTraversal struct{ stream chan dht.PeersValues }

func (a emptyTraversal) Close()                        {}
func (a emptyTraversal) Peers() <-chan dht.PeersValues { return a.stream }

func TestSparseDHTLookupGuard(t *testing.T) {
	tor, c := newNetworkBoundsTestConn(t, TestingConfig(t), false)
	if !tor.needsDHTLookup() {
		t.Fatal("empty magnet should retry")
	}
	tor.metadataDialingPaused = true
	if tor.needsDHTLookup() {
		t.Fatal("queued magnet retried")
	}
	tor.metadataDialingPaused = false
	tor.conns[c] = struct{}{}
	if tor.needsDHTLookup() {
		t.Fatal("connected torrent retried")
	}
	delete(tor.conns, c)
	tor.networkingEnabled.Clear()
	if tor.needsDHTLookup() {
		t.Fatal("networking is off")
	}
}
func TestSparseDHTRetryWaitsForCompletion(t *testing.T) {
	tor, _ := newNetworkBoundsTestConn(t, TestingConfig(t), false)
	s := &lookupStub{stream: make(chan dht.PeersValues)}
	close(s.stream)
	done := make(chan struct{})
	tor.cl.unlock()
	defer tor.cl.lock()
	tor.waitDHTRound(s, done, 20*time.Millisecond, []time.Duration{time.Millisecond})
	if s.calls != 0 {
		t.Fatal("overlapping lookups")
	}
	close(done)
	tor.waitDHTRound(s, done, 80*time.Millisecond, []time.Duration{time.Millisecond, time.Millisecond})
	if s.calls != 2 || tor.PayloadActivity().ExtraDHTLookups != 2 {
		t.Fatalf("got %d lookups", s.calls)
	}
}
func TestSparseDHTPrivate(t *testing.T) {
	tor, _ := newNetworkBoundsTestConn(t, TestingConfig(t), true)
	private := true
	tor.info.Private = &private
	if tor.needsDHTLookup() {
		t.Fatal("private lookup")
	}
}

func TestSparseDHTSilentConnection(t *testing.T) {
	tor, c := newNetworkBoundsTestConn(t, TestingConfig(t), false)
	tor.conns[c] = struct{}{}
	defer delete(tor.conns, c)
	c.completedHandshake = time.Now().Add(-9 * time.Second)
	if !tor.needsDHTLookup() {
		t.Fatal("a non-metadata peer blocked rediscovery")
	}
	c.PeerExtensionIDs = map[pp.ExtensionName]pp.ExtensionNumber{pp.ExtensionNameMetadata: 1}
	if tor.needsDHTLookup() {
		t.Fatal("did not respect metadata negotiation")
	}
	c.completedHandshake = time.Now().Add(-time.Minute)
	if !tor.needsDHTLookup() {
		t.Fatal("silent peer stalled metadata")
	}
	tor.lastMetadataProgress = time.Now()
	if tor.needsDHTLookup() {
		t.Fatal("metadata is arriving")
	}
	tor.lastMetadataProgress = time.Time{}
	tor.metadataDialingPaused = true
	if tor.needsDHTLookup() {
		t.Fatal("queued magnet bypassed turn")
	}
}

func TestSparseDHTMissingSelectedPieces(t *testing.T) {
	tor, c := newNetworkBoundsTestConn(t, TestingConfig(t), true)
	tor.downloadPiecesLocked(0, tor.numPieces())
	until := time.Now().Add(3 * time.Second)
	for !tor.needData() && time.Now().Before(until) {
		tor.cl.unlock()
		time.Sleep(5 * time.Millisecond)
		tor.cl.lock()
	}
	if !tor.needData() {
		t.Fatal("fixture not ready")
	}
	tor.conns[c] = struct{}{}
	defer delete(tor.conns, c)
	c.completedHandshake = time.Now()
	if tor.needsDHTLookup() {
		t.Fatal("did not wait for bitfield")
	}
	c.completedHandshake = time.Now().Add(-time.Minute)
	if !tor.needsDHTLookup() {
		t.Fatal("peer with no wanted pieces suppressed lookup")
	}
	c.peerSentHaveAll = true
	c.peerChoking = false
	if tor.needsDHTLookup() {
		t.Fatal("healthy peer triggered lookup")
	}
	c.peerChoking = true
	if !tor.needsDHTLookup() {
		t.Fatal("indefinite choke prevented lookup")
	}
	tor.lastPayload = time.Now()
	if tor.needsDHTLookup() {
		t.Fatal("active payload triggered lookup")
	}
	tor.lastPayload = time.Time{}
	c.requestState.Requests.Add(0)
	if tor.needsDHTLookup() {
		t.Fatal("inflight data triggered lookup")
	}
	c.requestState.Requests.CheckedRemove(0)
	tor.disallowDataDownloadLocked()
	if tor.needsDHTLookup() {
		t.Fatal("paused torrent triggered lookup")
	}
}

func TestSparseDHTReplyCounters(t *testing.T) {
	tor, _ := newNetworkBoundsTestConn(t, TestingConfig(t), false)
	stream := make(chan dht.PeersValues, 2)
	stream <- dht.PeersValues{}
	stream <- dht.PeersValues{Peers: []dht.Peer{{Port: 0}}}
	close(stream)
	tor.cl.unlock()
	defer tor.cl.lock()
	tor.consumeDhtAnnouncePeers(stream)
	got := tor.PayloadActivity()
	if got.DHTReplies != 2 || got.DHTCandidates != 0 || got.DHT != 0 {
		t.Fatalf("empty replies counted as sources: %+v", got)
	}
}

func TestCollapsedDHTOnlyForDuplicateRoutes(t *testing.T) {
	tor, _ := newNetworkBoundsTestConn(t, TestingConfig(t), false)
	next := krpc.NodeInfo{Addr: krpc.NodeAddr{IP: net.IPv4(192, 0, 2, 5), Port: 6881}}
	reply := dht.PeersValues{NodeInfo: next, Return: krpc.Return{Nodes: krpc.CompactIPv4NodeInfo{next, next, next, next}}}
	consume := func(v dht.PeersValues) {
		stream := make(chan dht.PeersValues, 1)
		stream <- v
		close(stream)
		tor.consumeDhtAnnouncePeers(stream)
	}
	tor.cl.unlock()
	defer tor.cl.lock()
	if tor.collapsedDHT(0) {
		t.Fatal("silent network identified as repeated")
	}
	consume(reply)
	if !tor.collapsedDHT(0) || tor.collapsedDHT(1) {
		t.Fatal("address families confused")
	}
	now := time.Now()
	if !tor.claimDHTRefresh(0, now) || tor.claimDHTRefresh(0, now.Add(time.Second)) {
		t.Fatal("did not share refresh cooldown")
	}
	tor.cl.lock()
	tor.metadataDialingPaused = true
	tor.cl.unlock()
	if tor.collapsedDHT(0) || tor.claimDHTRefresh(0, now.Add(time.Minute)) {
		t.Fatal("queued task refreshed")
	}
	tor.cl.lock()
	tor.metadataDialingPaused = false
	tor.cl.unlock()
	reply.Return.Nodes[1].Addr.Port++
	consume(reply)
	if tor.collapsedDHT(0) {
		t.Fatal("diverse referrals ignored")
	}
}

func TestCollapsedDHTIPv6AndConcurrentRefresh(t *testing.T) {
	tor, _ := newNetworkBoundsTestConn(t, TestingConfig(t), false)
	next := krpc.NodeInfo{Addr: krpc.NodeAddr{IP: net.ParseIP("2001:db8::1"), Port: 6881}}
	reply := dht.PeersValues{NodeInfo: next, Return: krpc.Return{Nodes6: krpc.CompactIPv6NodeInfo{next, next}}}
	tor.dhtReferrals[1].observe(reply)
	tor.cl.unlock()
	defer tor.cl.lock()
	if !tor.collapsedDHT(1) || tor.collapsedDHT(0) {
		t.Fatal("IPv6 referrals not isolated")
	}
	now := time.Now()
	results := make(chan bool, 16)
	for range cap(results) {
		go func() { results <- tor.claimDHTRefresh(1, now) }()
	}
	var got int
	for range cap(results) {
		if <-results {
			got++
		}
	}
	if got != 1 {
		t.Fatalf("saw %d refresh owners", got)
	}
}

func TestColdRetryBudget(t *testing.T) {
	tor, _ := newNetworkBoundsTestConn(t, TestingConfig(t), false)
	check := func(i int, want time.Duration) {
		tor.cl.unlock()
		got := tor.coldRetryDelay(i, time.Minute)
		tor.cl.lock()
		if got != want {
			t.Fatalf("%d: %v", i, got)
		}
	}
	check(0, 2*time.Second)
	check(1, 6*time.Second)
	check(2, 20*time.Second)
	check(3, time.Minute)
	tor.metadataDialingPaused = true
	check(0, time.Minute)
	tor.metadataDialingPaused = false
	tor.dhtCandidates++
	check(0, 2*time.Second)
	tor.lastPayload = time.Now()
	check(0, time.Minute)
}

func TestColdTorrentRetriesOnlyBeforeFirstData(t *testing.T) {
	tor, c := newNetworkBoundsTestConn(t, TestingConfig(t), true)
	tor.downloadPiecesLocked(0, tor.numPieces())
	until := time.Now().Add(3 * time.Second)
	for !tor.needData() && time.Now().Before(until) {
		tor.cl.unlock()
		time.Sleep(time.Millisecond)
		tor.cl.lock()
	}
	check := func(want time.Duration) {
		tor.cl.unlock()
		got := tor.coldRetryDelay(0, 8*time.Second)
		tor.cl.lock()
		if got != want {
			t.Fatalf("got %v want %v", got, want)
		}
	}
	check(2 * time.Second)
	tor.conns[c] = struct{}{}
	check(8 * time.Second)
	delete(tor.conns, c)
	private := true
	tor.info.Private = &private
	check(8 * time.Second)
	private = false
	tor.lastPayload = time.Now()
	check(8 * time.Second)
	tor.lastPayload = time.Time{}
	tor.disallowDataDownloadLocked()
	check(8 * time.Second)
}

func TestLegacyPeerCannotSupplyMetadata(t *testing.T) {
	tor, c := newNetworkBoundsTestConn(t, TestingConfig(t), false)
	tor.conns[c] = struct{}{}
	defer delete(tor.conns, c)
	c.completedHandshake = time.Now()
	check := func(want time.Duration) {
		t.Helper()
		tor.cl.unlock()
		got := tor.coldRetryDelay(0, 8*time.Second)
		tor.cl.lock()
		if got != want {
			t.Fatalf("retry delay %v, want %v", got, want)
		}
	}
	check(2 * time.Second)
	c.PeerExtensionBytes.SetBit(pp.ExtensionBitLtep, true)
	check(8 * time.Second)
	c.PeerExtensionBytes.SetBit(pp.ExtensionBitLtep, false)
	tor.metadataDialingPaused = true
	check(8 * time.Second)
	tor.metadataDialingPaused = false
	tor.lastMetadataProgress = time.Now()
	check(8 * time.Second)
}
