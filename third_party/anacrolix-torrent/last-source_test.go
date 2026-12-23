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
	tor.chunkSize = 16 << 10
	tor.conns[c] = struct{}{}
	if got := c.nominalMaxRequests(); got != 64 {
		t.Fatal("sole supplier", got)
	}
	tor.chunkSize = 32 << 10
	if got := c.nominalMaxRequests(); got != 16 {
		t.Fatal("oversized chunks", got)
	}
	tor.chunkSize = 16 << 10
	c.PeerMaxRequests = 4
	if got := c.nominalMaxRequests(); got != 4 {
		t.Fatal(got)
	}
	c.PeerMaxRequests = 256
	tor.conns[new(PeerConn)] = struct{}{}
	if got := c.nominalMaxRequests(); got != 16 {
		t.Fatal("two peers", got)
	}
	tor.conns[new(PeerConn)] = struct{}{}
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
	tor.retryProductiveSource(p, 1)
	delete(tor.conns, peer)
	if tor.lastSourceRetry != nil {
		t.Fatal("another peer is active")
	}
	tor.retryProductiveSource(p, 1)
	first := tor.lastSourceRetry
	if first == nil {
		t.Fatal("missing retry for drained swarm")
	}
	tor.retryProductiveSource(p, 1)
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
	tor.retryProductiveSource(p, 1)
	if tor.lastSourceRetry != nil {
		t.Fatal("retry during cooldown")
	}
	tor.retryProductiveSource(p, 512<<10)
	if tor.lastSourceRetry == nil {
		t.Fatal("a second productive disconnect was lost")
	}
	tor.cancelLastSourceRetry()
	tor.lastSourceRetryAt = time.Time{}
	tor.retryProductiveSource(p, 512<<10)
	if tor.lastSourceRetry == nil {
		t.Fatal("missing quick retry")
	}
	tor.cancelLastSourceRetry()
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

func TestFastSourceQuietWindow(t *testing.T) {
	tor, c := newNetworkBoundsTestConn(t, TestingConfig(t), true)
	tor.downloadPiecesLocked(0, tor.numPieces())
	deadline := time.Now().Add(3 * time.Second)
	for !tor.needData() && time.Now().Before(deadline) {
		tor.cl.unlock()
		time.Sleep(5 * time.Millisecond)
		tor.cl.lock()
	}
	tor.conns[c] = struct{}{}
	defer delete(tor.conns, c)
	now := time.Now()
	c.completedHandshake = now.Add(-30 * time.Second)
	c.lastPayload = now.Add(-21 * time.Second)
	c.lastMessageReceived = c.lastPayload
	c.lastRequestUpdate = c.lastPayload
	c.retryable = true
	c.peerChoking = false
	for i := range 4 {
		c.requestState.Requests.Add(RequestIndex(i))
	}
	defer func() {
		for i := range 4 {
			c.requestState.Requests.CheckedRemove(RequestIndex(i))
		}
	}()
	c._stats.BytesReadUsefulData.Add(512 << 10)
	if c.quietWindow() != quietSourceInterval {
		t.Fatal("slow contributor lost its original grace period")
	}
	c.completedHandshake = c.lastPayload.Add(-time.Second)
	if c.quietWindow() != fastSourceInterval || !c.quietSourceStalled(now) {
		t.Fatal("fast single source was not eligible")
	}
	c.requestState.Requests.CheckedRemove(3)
	c.requestState.Requests.CheckedRemove(2)
	if !c.quietSourceStalled(now) {
		t.Fatal("partial drain hid a fast, silent peer")
	}
	c.requestState.Requests.CheckedRemove(1)
	if !c.quietSourceStalled(now) {
		t.Fatal("one pending request still needs a reply")
	}
	c.requestState.Requests.CheckedRemove(0)
	if c.quietSourceStalled(now) {
		t.Fatal("idle source without pending requests")
	}
	c.requestState.Requests.Add(0)
	c.requestState.Requests.Add(1)
	c.requestState.Requests.Add(2)
	c.requestState.Requests.Add(3)
	c.lastMessageReceived = now.Add(-time.Second)
	if c.quietSourceStalled(now) {
		t.Fatal("recent message ignored")
	}
	c.lastMessageReceived = c.lastPayload
	c.peerChoking = true
	if c.quietSourceStalled(now) {
		t.Fatal("choked source lost")
	}
	c.peerChoking = false
	tor.lastSourceRetryAt = now.Add(-25 * time.Second)
	if c.quietSourceStalled(now) {
		t.Fatal("would close while retry is cooling down")
	}
	tor.lastSourceRetryAt = time.Time{}
	// Synthetic in-flight IDs are not in the torrent's request scheduler.
	// Exercise the pause gate without attempting to cancel those fake IDs.
	tor.dataDownloadDisallowed.Set()
	if c.quietSourceStalled(now) {
		t.Fatal("paused torrent retried")
	}
}

func TestOnlyEmptyPeerCannotReplaceSupplier(t *testing.T) {
	tor, c := newNetworkBoundsTestConn(t, TestingConfig(t), true)
	tor.downloadPiecesLocked(0, tor.numPieces())
	deadline := time.Now().Add(3 * time.Second)
	for !tor.needData() && time.Now().Before(deadline) {
		tor.cl.unlock()
		time.Sleep(time.Millisecond)
		tor.cl.lock()
	}
	tor.conns[c] = struct{}{}
	defer delete(tor.conns, c)
	c.peerChoking = true
	p := PeerInfo{Source: PeerSourceTracker}
	if tor.canRetryLastSource(p) {
		t.Fatal("handshake alone treated as empty")
	}
	c.peerMinPieces = 1
	if !tor.canRetryLastSource(p) {
		t.Fatal("empty bitfield blocked recovery")
	}
	c.requestState.Requests.Add(0)
	if tor.canRetryLastSource(p) {
		t.Fatal("outstanding request ignored")
	}
	c.requestState.Requests.CheckedRemove(0)
	private := true
	tor.info.Private = &private
	tor.announceList = [][]string{{"https://tracker.invalid/announce"}}
	if tor.canRetryLastSource(p) {
		t.Fatal("expanded private retry")
	}
	private = false
	supplier := new(PeerConn)
	supplier.t = tor
	tor.conns[supplier] = struct{}{}
	defer delete(tor.conns, supplier)
	if !supplier.soleSource() {
		t.Fatal("empty peer suppressed the only supplier")
	}
	c.peerChoking = false
	if supplier.soleSource() {
		t.Fatal("unchoke ignored")
	}
	c.peerChoking = true
	c._peerPieces.Add(0)
	if supplier.soleSource() {
		t.Fatal("HAVE ignored")
	}
	delete(tor.conns, supplier)
	if tor.canRetryLastSource(p) {
		t.Fatal("replacement peer ignored")
	}
}
