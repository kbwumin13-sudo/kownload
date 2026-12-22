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
