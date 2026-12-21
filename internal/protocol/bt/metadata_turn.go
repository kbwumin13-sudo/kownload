package bt

import (
	"context"
	"sync/atomic"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/GopeedLab/gopeed/pkg/util"
	"github.com/anacrolix/torrent"
)

// The native clients are shared across fetchers. Bound the number of background
// magnets actively seeking new connections, independently of file transfers.
// The time slice never expires a download or destroys its torrent.
var backgroundDiscovery = newMetadataGate(8, 15*time.Second)

type metadataGate struct {
	slots    chan struct{}
	waiting  atomic.Int32
	interval time.Duration
}

func newMetadataGate(n int, interval time.Duration) *metadataGate {
	return &metadataGate{slots: make(chan struct{}, n), interval: interval}
}

func (g *metadataGate) enter(ctx context.Context, closed <-chan struct{}) bool {
	g.waiting.Add(1)
	defer g.waiting.Add(-1)
	select {
	case g.slots <- struct{}{}:
		return true
	case <-ctx.Done():
		return false
	case <-closed:
		return false
	}
}

func (g *metadataGate) leave() { <-g.slots }

func (f *Fetcher) discoveryTurn(ctx context.Context, req *base.Request) (*metadataGate, error) {
	if util.ParseSchema(req.URL) != "MAGNET" {
		return nil, nil
	}
	g := backgroundDiscovery
	f.discoveryQueued.Store(true)
	defer f.discoveryQueued.Store(false)
	if !g.enter(ctx, f.torrentDropCtx.Done()) {
		return nil, &metadataResolveError{cause: context.Canceled}
	}
	return g, nil
}

// Wait without any fetcher or downloader lock. A parked torrent keeps its
// known peer list and established sessions. Metadata can arrive while parked.
func (g *metadataGate) wait(ctx context.Context, closed <-chan struct{}, t *torrent.Torrent, queued *atomic.Bool) {
	var timer *time.Timer
	var tick <-chan time.Time
	held := false
	if g != nil {
		held = true
		defer func() {
			if held {
				g.leave()
			}
		}()
		timer = time.NewTimer(g.interval)
		defer timer.Stop()
		tick = timer.C
	}
	for {
		select {
		case <-ctx.Done():
			return
		case <-closed:
			return
		case <-t.Closed():
			return
		case <-t.GotInfo():
			return
		case <-tick:
			if g.waiting.Load() == 0 {
				timer.Reset(g.interval)
				continue
			}
			// Do not change a shared preview's connection policy.
			lock.Lock()
			ref := torrentRefs[t]
			parked := ref != nil && ref.count == 1
			if parked {
				t.SetMetadataDialingPaused(true)
			}
			lock.Unlock()
			queued.Store(true)
			g.leave()
			g.waiting.Add(1)
			held = false
			select {
			case g.slots <- struct{}{}:
				held = true
			case <-ctx.Done():
			case <-closed:
			case <-t.Closed():
			case <-t.GotInfo():
			}
			g.waiting.Add(-1)
			queued.Store(false)
			if parked {
				t.SetMetadataDialingPaused(false)
			}
			if !held {
				return
			}
			timer.Reset(g.interval)
		}
	}
}
