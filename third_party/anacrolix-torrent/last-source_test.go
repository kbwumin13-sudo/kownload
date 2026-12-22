package torrent

import (
	"testing"
	"time"
)

func TestWeakSourceWindow(t *testing.T) {
	tor := &Torrent{conns: make(map[*PeerConn]struct{})}
	c := new(PeerConn)
	c.t = tor
	c.peakRequests = 1
	c.PeerMaxRequests = 64
	if got := c.nominalMaxRequests(); got != 16 {
		t.Fatal(got)
	}
	c.PeerMaxRequests = 4
	if got := c.nominalMaxRequests(); got != 4 {
		t.Fatal(got)
	}
	for range 3 {
		tor.conns[new(PeerConn)] = struct{}{}
	}
	if got := c.nominalMaxRequests(); got != 2 {
		t.Fatal(got)
	}
}
func TestLastSourcePauseAndCancel(t *testing.T) {
	tor := &Torrent{}
	tor.lastSourceRetry = time.AfterFunc(time.Hour, func() {})
	tor.cancelLastSourceRetry()
	tor.cancelLastSourceRetry()
	if tor.lastSourceRetry != nil || tor.canRetryLastSource(PeerInfo{}) {
		t.Fatal("retry without metadata")
	}
	tor.dataDownloadDisallowed.Set()
	if tor.canRetryLastSource(PeerInfo{}) {
		t.Fatal("paused torrent retried")
	}
}

func TestLastSourceBoundedRetry(t *testing.T) {
	tor, peer := newNetworkBoundsTestConn(t, TestingConfig(t), true)
	tor.downloadPiecesLocked(0, tor.numPieces())
	// Let the initial local piece check finish before simulating a disconnect.
	deadline := time.Now().Add(3 * time.Second)
	for !tor.needData() && time.Now().Before(deadline) {
		tor.cl.unlock()
		time.Sleep(5 * time.Millisecond)
		tor.cl.lock()
	}
	if !tor.needData() {
		t.Fatal("fixture not ready")
	}
	p := PeerInfo{Source: PeerSourceTracker}
	tor.conns[peer] = struct{}{}
	tor.retryLastSource(p)
	delete(tor.conns, peer)
	if tor.lastSourceRetry != nil {
		t.Fatal("another peer is active")
	}
	tor.retryLastSource(p)
	first := tor.lastSourceRetry
	if first == nil {
		t.Fatal("missing retry for drained swarm")
	}
	tor.retryLastSource(p)
	if tor.lastSourceRetry != first {
		t.Fatal("duplicate timer")
	}
	tor.disallowDataDownloadLocked()
	if tor.lastSourceRetry != nil {
		t.Fatal("pause retained retry")
	}
	tor.dataDownloadDisallowed.Clear()
	tor.updateAllPiecePriorities("test")
	tor.lastSourceRetryAt = time.Now()
	tor.retryLastSource(p)
	if tor.lastSourceRetry != nil {
		t.Fatal("retry during cooldown")
	}
	tor.lastSourceRetryAt = time.Time{}
	private := true
	tor.info.Private = &private
	if tor.canRetryLastSource(p) {
		t.Fatal("no private tracker")
	}
	tor.announceList = [][]string{{"https://tracker.invalid/announce"}}
	if !tor.canRetryLastSource(p) || tor.canRetryLastSource(PeerInfo{Source: PeerSourceDhtGetPeers}) {
		t.Fatal("private tracker guard")
	}
	tor.announceList = nil
}

func TestProductiveSolePeerQueueBounds(t *testing.T) {
	tor := &Torrent{conns: make(map[*PeerConn]struct{})}
	c := new(PeerConn)
	c.t = tor
	tor.conns[c] = struct{}{}
	tor.chunkSize = 16 << 10
	c.PeerMaxRequests = 4096
	c.peakRequests = 3000
	if got := c.nominalMaxRequests(); got != 2*maxLocalToRemoteRequests {
		t.Fatal(got)
	}
	c.PeerMaxRequests = 512
	if got := c.nominalMaxRequests(); got != 512 {
		t.Fatal(got)
	}
	c.PeerMaxRequests = 4096
	tor.chunkSize = 32 << 10
	if got := c.nominalMaxRequests(); got != maxLocalToRemoteRequests {
		t.Fatal(got)
	}
	tor.chunkSize = 16 << 10
	tor.conns[new(PeerConn)] = struct{}{}
	if got := c.nominalMaxRequests(); got != maxLocalToRemoteRequests {
		t.Fatal(got)
	}
}
