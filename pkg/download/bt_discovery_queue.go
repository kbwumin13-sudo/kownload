package download

import (
	"context"
	"slices"

	"github.com/GopeedLab/gopeed/pkg/base"
)

// Limit additional live metadata lookups independently of payload slots.
// Beyond this allowance a magnet keeps its ordinary slot.
const maxBackgroundMagnets = 8

type readyMagnet struct {
	task       *Task
	generation uint64
	granted    chan struct{}
}

// Both transitions run outside Task.lock. The scheduler, never the fetcher,
// owns admission. A stale transition must not affect a resumed task.
func (d *Downloader) beginMagnetLookup(task *Task, generation uint64) bool {
	d.lock.Lock()
	defer d.lock.Unlock()
	task.statusLock.Lock()
	defer task.statusLock.Unlock()
	if d.closed.Load() || d.getTaskLocked(task.ID) != task || task.runGeneration != generation || task.getStatus() != base.DownloadStatusRunning {
		return false
	}
	count := 0
	for _, other := range d.tasks {
		if other.btLookup.Load() && other.getStatus() == base.DownloadStatusRunning {
			count++
		}
	}
	if count >= maxBackgroundMagnets {
		return false
	}
	task.btLookup.Store(true)
	d.notifyRunning()
	return true
}

func (d *Downloader) awaitMagnetAdmission(ctx context.Context, task *Task, generation uint64) error {
	r := &readyMagnet{task: task, generation: generation, granted: make(chan struct{})}
	d.lock.Lock()
	d.readyMagnets = append(d.readyMagnets, r)
	d.admitReadyMagnetsLocked()
	d.lock.Unlock()
	select {
	case <-r.granted:
		return ctx.Err()
	case <-ctx.Done():
		d.lock.Lock()
		if i := slices.Index(d.readyMagnets, r); i >= 0 {
			d.readyMagnets = slices.Delete(d.readyMagnets, i, i+1)
		}
		d.lock.Unlock()
		return ctx.Err()
	}
}

func (d *Downloader) admitReadyMagnetsLocked() {
	for len(d.readyMagnets) > 0 && d.remainRunningCount() > 0 {
		r := d.readyMagnets[0]
		d.readyMagnets = slices.Delete(d.readyMagnets, 0, 1)
		t := r.task
		t.statusLock.Lock()
		if !d.closed.Load() && d.getTaskLocked(t.ID) == t && t.runGeneration == r.generation && t.getStatus() == base.DownloadStatusRunning {
			t.btLookup.Store(false)
		}
		t.statusLock.Unlock()
		close(r.granted)
	}
}
