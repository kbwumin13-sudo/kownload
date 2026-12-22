package download

import (
	"context"
	"slices"
	"time"

	"github.com/GopeedLab/gopeed/internal/protocol/bt"
	"github.com/GopeedLab/gopeed/pkg/base"
)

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

// Only surrender a slot when another task could actually use it. Reserve a
// bounded number of extra swarm lookups before touching the protocol lock.
func (d *Downloader) reserveIdleLookup() bool {
	d.lock.Lock()
	defer d.lock.Unlock()
	if d.closed.Load() || d.idleLookups >= 8 || len(d.readyMagnets)+len(d.waitTasks) == 0 || d.remainRunningCount() > 0 {
		return false
	}
	if len(d.readyMagnets) == 0 {
		now := time.Now()
		if !slices.ContainsFunc(d.waitTasks, func(w *Task) bool {
			return w.getStatus() == base.DownloadStatusWait && !w.handoffHeld() && !w.creationHeld() && !w.notBeforeTime().After(now)
		}) {
			return false
		}
	}
	d.idleLookups++
	return true
}

func (d *Downloader) monitorIdleBT(ctx context.Context, t *Task, f *bt.Fetcher, generation uint64) {
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	next := time.Now().Add(2500 * time.Millisecond)
	for {
		select {
		case <-ctx.Done():
			return
		case now := <-tick.C:
			if d.closed.Load() || t.getStatus() != base.DownloadStatusRunning {
				return
			}
			if now.Before(next) || !d.reserveIdleLookup() {
				continue
			}
			parked := f.SuspendIdlePayload(ctx)

			active := parked && d.beginMagnetLookup(t, generation)
			if active {
				// The same run owns its files while it waits. Recheck periodically
				// even with no peer so a large queue can rotate through the cap.
				until := now.Add(time.Minute)
			wait:
				for {
					select {
					case <-ctx.Done():
						break wait
					case now = <-tick.C:
						if f.IdlePayloadReady() || !now.Before(until) {
							break wait
						}
					}
				}
			}
			d.lock.Lock()
			d.idleLookups--
			d.lock.Unlock()
			if !parked {
				continue
			}
			if !active || ctx.Err() != nil || d.awaitMagnetAdmission(ctx, t, generation) != nil {
				return
			}
			f.ResumeIdlePayload(ctx)
			next = time.Now().Add(5 * time.Second)
		}
	}
}
