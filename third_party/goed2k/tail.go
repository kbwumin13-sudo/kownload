package goed2k

import "github.com/monkeyWie/goed2k/data"

// When no ordinary requests remain, give one lagging block to a proven
// supplier or let a newly granted source try one old block. Keep the first copy alive until either one finishes. A peer's
// speed class at request time cannot detect a mid-block slowdown.
func (p *PeerConnection) pickLateBlock(now int64) (data.PieceBlock, bool) {
	var block data.PieceBlock
	t := p.transfer
	if t == nil || p.peerInfo == nil || p.waitingSlot || p.remoteQueueRank > 0 || len(p.downloadQueue) != 0 || t.IsPaused() || t.IsAborted() {
		return block, false
	}
	probe := !p.receivedBlock
	if probe {
		if !p.downloadGranted || now < t.nextTailProbe {
			return block, false
		}
	} else if p.lastBlockDuration <= 0 || now-p.lastPayload > Seconds(6) {
		return block, false
	}
	picker := &t.picker
	if picker.NumDownloadingPieces() > RequestQueueSize || picker.NumHave()+picker.NumDownloadingPieces() != picker.TotalPieces() {
		return block, false
	}
	pending := 0
	for _, dp := range picker.downloadingPieces {
		for _, b := range dp.Blocks {
			if b.IsFree() {
				return block, false
			}
			if b.IsRequested() {
				if probe && b.downloadersCount > 1 {
					return block, false
				}
				pending++
			}
		}
	}
	if pending == 0 || pending > RequestQueueSize {
		return block, false
	}
	var best *DownloadingBlock
	var bestAge int64
	var bestReceived int64
	for _, owner := range t.connections {
		if owner == nil || owner == p || owner.IsDisconnecting() {
			continue
		}
		for _, req := range owner.downloadQueue {
			b := req.Block
			age := now - req.CreateTime
			if !pieceAllowed(&p.remotePieces, b.PieceIndex) || age < max(Seconds(2), 2*p.lastBlockDuration) || req.Received*4 >= req.DataSize*3 {
				continue
			}
			dp := picker.GetDownloadingPiece(b.PieceIndex)
			if dp == nil {
				continue
			}
			state := &dp.Blocks[b.PieceBlock]
			if !state.IsRequested() || state.downloadersCount != 1 || state.lastDownloader != owner.GetPeer() || state.lastDownloader == p.GetPeer() {
				continue
			}
			// Prefer a request with no data yet. Avoid wasting a partially
			// downloaded block when another candidate is still untouched.
			if best == nil || req.Received < bestReceived || (req.Received == bestReceived && age > bestAge) {
				best, block, bestAge, bestReceived = state, b, age, req.Received
			}
		}
	}
	if best == nil {
		return block, false
	}
	if probe {
		t.nextTailProbe = now + Seconds(10)
	}
	best.Request(p.GetPeer(), p.Speed())
	return block, true
}
