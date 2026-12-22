package download

import (
	"github.com/GopeedLab/gopeed/internal/protocol/bt"
	"github.com/GopeedLab/gopeed/pkg/base"
)

// SupplyBTMetadata runs while ResolveTask holds the operation lock. The
// original start path still owns persistence, path checks and slot admission.
func (d *Downloader) SupplyBTMetadata(id string, raw []byte) error {
	return d.withWaitingMagnet(id, func(f *bt.Fetcher) error { return f.SupplyMetadata(raw) })
}

func (d *Downloader) TryPublicBTTrackers(id string) error {
	return d.withWaitingMagnet(id, (*bt.Fetcher).TryPublicTrackers)
}

func (d *Downloader) withWaitingMagnet(id string, apply func(*bt.Fetcher) error) error {
	t := d.getTask(id)
	if t == nil {
		return ErrTaskNotFound
	}
	t.statusLock.Lock()
	defer t.statusLock.Unlock()
	f, ok := t.fetcher.(*bt.Fetcher)
	if d.closed.Load() || !ok || t.getStatus() != base.DownloadStatusRunning || !t.btLookup.Load() {
		return bt.ErrNotWaiting
	}
	return apply(f)
}
