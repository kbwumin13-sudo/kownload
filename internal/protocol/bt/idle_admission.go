package bt

import "context"

// An infohash can be held by another task or a metadata preview. Its payload
// gate belongs to the whole torrent, so only park an exclusive owner.
func (f *Fetcher) SuspendIdlePayload(ctx context.Context) bool {
	f.opMu.Lock()
	defer f.opMu.Unlock()
	if ctx.Err() != nil || f.heldTorrent == nil || !f.torrentReady.Load() {
		return false
	}
	lock.Lock()
	defer lock.Unlock()
	ref := torrentRefs[f.heldTorrent]
	return ref != nil && ref.count == 1 && f.heldTorrent.SuspendIdlePayload()
}

func (f *Fetcher) IdlePayloadReady() bool {
	f.opMu.Lock()
	defer f.opMu.Unlock()
	return f.heldTorrent == nil || f.heldTorrent.IdlePayloadReady()
}

// Reopening the gate must not rerun Start, output binding or the upload loop.
func (f *Fetcher) ResumeIdlePayload(ctx context.Context) {
	f.opMu.Lock()
	defer f.opMu.Unlock()
	if ctx.Err() == nil && f.heldTorrent != nil {
		f.heldTorrent.AllowDataDownload()
	}
}
