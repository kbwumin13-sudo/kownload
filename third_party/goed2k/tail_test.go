package goed2k

import (
	"github.com/monkeyWie/goed2k/data"
	"github.com/monkeyWie/goed2k/protocol"
	"testing"
)

func TestTailHandoffOnlyForLateOutstandingBlocks(t *testing.T) {
	s, tr := testDownload(t)
	slow := NewPeerConnection(s, protocol.NewEndpoint(1<<26, 4662), tr, &Peer{})
	fast := NewPeerConnection(s, protocol.NewEndpoint(1<<27, 4662), tr, &Peer{})
	tr.connections = []*PeerConnection{slow, fast}
	tr.picker.DownloadPiece(0)
	dp := tr.picker.GetDownloadingPiece(0)
	for i := 1; i < dp.TotalBlocks(); i++ {
		dp.FinishBlock(i)
	}
	b := data.NewPieceBlock(0, 0)
	dp.RequestBlock(0, slow.GetPeer(), PeerSpeedFast)
	slow.downloadQueue = []PendingBlock{NewPendingBlock(b, tr.Size())}
	now := CurrentTime()
	fast.receivedBlock = true
	fast.lastPayload = now
	fast.lastBlockDuration = 500
	if _, ok := fast.pickLateBlock(now); ok {
		t.Fatal("fresh block was duplicated")
	}
	slow.downloadQueue[0].CreateTime = now - Seconds(3)
	fast.lastBlockDuration = Seconds(2)
	if _, ok := fast.pickLateBlock(now); ok {
		t.Fatal("slower helper took work")
	}
	fast.lastBlockDuration = 500
	slow.downloadQueue[0].Received = BlockSize - 1
	if _, ok := fast.pickLateBlock(now); ok {
		t.Fatal("almost complete block duplicated")
	}
	slow.downloadQueue[0].Received = 0
	if got, ok := fast.pickLateBlock(now); !ok || got != b {
		t.Fatal("fast peer could not help")
	}
	if _, ok := fast.pickLateBlock(now); ok {
		t.Fatal("third owner allowed")
	}
	if !tr.picker.MarkAsWriting(b) {
		t.Fatal("winning write lost")
	}
	slow.AbortAllRequests()
	if !dp.Blocks[0].IsWriting() || tr.picker.MarkAsWriting(b) {
		t.Fatal("late abort reopened winning write")
	}
}
func TestEndgameLoserCannotReleaseAnotherPeer(t *testing.T) {
	a, b := &Peer{}, &Peer{}
	var x DownloadingBlock
	x.Request(a, PeerSpeedSlow)
	x.Request(b, PeerSpeedFast)
	x.Abort(b)
	x.Abort(b)
	if x.downloadersCount != 1 || x.lastDownloader != a || !x.IsRequested() {
		t.Fatal("remaining owner lost")
	}
	x.Abort(a)
	if !x.IsFree() {
		t.Fatal("orphaned request")
	}
	x.Request(a, PeerSpeedSlow)
	x.Write()
	x.Finish()
	x.Abort(a)
	if !x.IsFinished() {
		t.Fatal("finished block released")
	}
}

func TestLateSourceGetsOneTailProbe(t *testing.T) {
	s, tr := testDownload(t)
	slow := NewPeerConnection(s, protocol.NewEndpoint(1<<26, 4662), tr, &Peer{})
	late := NewPeerConnection(s, protocol.NewEndpoint(1<<27, 4663), tr, &Peer{})
	other := NewPeerConnection(s, protocol.NewEndpoint(1<<28, 4664), tr, &Peer{})
	tr.connections = []*PeerConnection{slow, late, other}
	tr.picker.DownloadPiece(0)
	dp := tr.picker.GetDownloadingPiece(0)
	for i := 2; i < dp.TotalBlocks(); i++ {
		dp.FinishBlock(i)
	}
	now := CurrentTime()
	for i := 0; i < 2; i++ {
		dp.RequestBlock(i, slow.GetPeer(), PeerSpeedFast)
		r := NewPendingBlock(data.NewPieceBlock(0, i), tr.Size())
		r.CreateTime = now - Seconds(4)
		slow.downloadQueue = append(slow.downloadQueue, r)
	}
	slow.downloadQueue[0].Received = BlockSize / 2
	if _, ok := late.pickLateBlock(now); ok {
		t.Fatal("source has not been granted a slot")
	}
	late.downloadGranted = true
	other.downloadGranted = true
	if _, ok := late.pickLateBlock(now - Seconds(3)); ok {
		t.Fatal("duplicated fresh request")
	}
	b, ok := late.pickLateBlock(now)
	if !ok || b.PieceBlock != 1 {
		t.Fatal("late peer should first try the untouched block")
	}
	if _, ok := other.pickLateBlock(now); ok {
		t.Fatal("second unproven helper")
	}
	tr.picker.AbortDownload(b, late.GetPeer())
	if _, ok := other.pickLateBlock(now); ok {
		t.Fatal("probe failed, must back off")
	}
	if _, ok := other.pickLateBlock(now + Seconds(12)); !ok {
		t.Fatal("lost fallback after helper left")
	}
}
