package torrent

import (
	"github.com/anacrolix/dht/v2"
	pp "github.com/anacrolix/torrent/peer_protocol"
	"testing"
	"time"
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
