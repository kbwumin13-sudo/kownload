package qbtrial

import (
	"bytes"
	"context"

	"errors"

	"net/url"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/GopeedLab/gopeed/internal/controller"
	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/internal/protocol/bt"
	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/bt"
	"github.com/GopeedLab/gopeed/pkg/util"
	"github.com/anacrolix/torrent/metainfo"
)

// Each manager owns a single task. Desktop restores require the original
// reservation. Test builds may instead use a disposable harness session.
type FetcherManager struct {
	bt.FetcherManager
	mu      sync.Mutex
	owner   *Fetcher
	managed *Reservation
}

func (m *FetcherManager) Build() fetcher.Fetcher {
	return &Fetcher{manager: m, meta: &fetcher.FetcherMeta{}, closed: make(chan struct{}), wake: make(chan struct{}, 1)}
}

func (m *FetcherManager) Store(f fetcher.Fetcher) (any, error) {
	job, ok := f.(*Fetcher)
	if !ok || job.manager != m {
		return nil, errScope
	}
	if m.managed == nil {
		return &checkpoint{}, nil
	}
	job.op.Lock()
	defer job.op.Unlock()
	return &checkpoint{Info: job.cachedInfo, Progress: slices.Clone(job.progress)}, nil
}

func (m *FetcherManager) Restore() (any, func(*fetcher.FetcherMeta, any) fetcher.Fetcher) {
	return &checkpoint{}, func(meta *fetcher.FetcherMeta, saved any) fetcher.Fetcher {
		f := m.Build().(*Fetcher)
		f.meta = meta
		f.foreign = m.managed == nil
		if prior, ok := saved.(*checkpoint); ok && prior != nil && !f.foreign {
			f.cachedInfo = prior.Info
			f.progress = slices.Clone(prior.Progress)
		}
		return f
	}
}

func (m *FetcherManager) Close() error {
	m.mu.Lock()
	f := m.owner
	m.mu.Unlock()
	if f != nil {
		return f.Close()
	}
	return nil
}

type Fetcher struct {
	sourceBytes []byte
	cachedInfo  []byte
	recovery    recovery
	manager     *FetcherManager
	op          sync.Mutex
	meta        *fetcher.FetcherMeta
	foreign     bool
	s           *session
	started     bool
	closed      chan struct{}
	wake        chan struct{}
	cancelMu    sync.Mutex
	cancel      context.CancelFunc
	stats       model.Stats
	progress    fetcher.Progress
	files       []member
	lastList    time.Time
}

var _ fetcher.Fetcher = (*Fetcher)(nil)
var _ fetcher.TaskResolver = (*Fetcher)(nil)
var _ fetcher.StartPreparer = (*Fetcher)(nil)

func (f *Fetcher) Setup(*controller.Controller) {}

func (f *Fetcher) Meta() *fetcher.FetcherMeta { return f.meta }

func (f *Fetcher) Stats() any {
	f.op.Lock()
	defer f.op.Unlock()
	s := f.stats
	return &s
}

func (f *Fetcher) Progress() fetcher.Progress {
	f.op.Lock()
	defer f.op.Unlock()
	return slices.Clone(f.progress)
}

func (f *Fetcher) Patch(*base.Request, *base.Options) error { return errScope }

func (f *Fetcher) CancelResolve() {
	f.cancelMu.Lock()
	defer f.cancelMu.Unlock()
	if f.cancel != nil {
		f.cancel()
	}
}

func (f *Fetcher) Resolve(req *base.Request, opts *base.Options) error {
	return f.ResolveContext(context.Background(), req, opts)
}

func (f *Fetcher) ResolveContext(parent context.Context, req *base.Request, opts *base.Options) error {
	ctx, cancel := context.WithTimeout(parent, 45*time.Second)
	defer cancel()
	return f.ResolveTask(ctx, req, opts)
}

func (f *Fetcher) PrepareContext(ctx context.Context, req *base.Request, opts *base.Options) error {
	f.op.Lock()
	ready := f.s != nil && f.stats.MetadataReady
	allowed := !f.foreign && req != nil && opts != nil && f.meta.Req != nil && f.meta.Req.URL == req.URL && f.meta.Opts != nil && f.meta.Opts.Path == opts.Path
	f.op.Unlock()
	if !allowed {
		return errScope
	}
	if ready {
		return ctx.Err()
	}
	if f.manager.managed == nil {
		return errScope
	}
	return f.ResolveTask(ctx, req, opts)
}

func source(uri string) (string, []byte, error) {
	u, err := url.Parse(uri)
	if err != nil {
		return "", nil, errScope
	}
	if u.Scheme == "magnet" {
		m, err := metainfo.ParseMagnetV2Uri(uri)
		if err != nil || !m.InfoHash.Ok || m.V2InfoHash.Ok || len(u.Query()["xt"]) != 1 {
			return "", nil, errScope
		}
		return m.InfoHash.Value.String(), nil, nil
	}
	var data []byte
	switch u.Scheme {
	case "file", "":
		if u.Host != "" || !filepath.IsAbs(u.Path) || filepath.Ext(u.Path) != ".torrent" {
			return "", nil, errScope
		}
		st, err := os.Lstat(u.Path)
		if err != nil || !st.Mode().IsRegular() || st.Size() > 8<<20 {
			return "", nil, errScope
		}
		data, err = os.ReadFile(u.Path)
		if err != nil {
			return "", nil, errScope
		}
	case "data":
		_, data = util.ParseDataUri(uri)
	default:
		return "", nil, errScope
	}
	if len(data) == 0 || len(data) > 8<<20 {
		return "", nil, errScope
	}
	mi, err := metainfo.Load(bytes.NewReader(data))
	if err != nil {
		return "", nil, errScope
	}
	info, err := mi.UnmarshalInfo()
	if err != nil || !info.HasV1() || info.HasV2() {
		return "", nil, errScope
	}
	return mi.HashInfoBytes().String(), data, nil
}

func (f *Fetcher) acquire(ctx context.Context, req *base.Request, opts *base.Options) error {
	if f.foreign || req == nil || opts == nil || req.Proxy != nil || opts.Name != "" {
		return errScope
	}
	if f.s != nil {
		if f.meta.Req == nil || req.URL != f.meta.Req.URL || opts.Path != f.s.Root {
			return errScope
		}
		return f.s.action(ctx, "start", nil)
	}
	f.manager.mu.Lock()
	if f.manager.owner != nil && f.manager.owner != f {
		f.manager.mu.Unlock()
		return errScope
	}
	f.manager.owner = f
	f.manager.mu.Unlock()
	var s *session
	var err error
	if reservation := f.manager.managed; reservation != nil {
		if err = reservation.Check(req.URL, opts.Path); err != nil {
			return err
		}
		s, err = reservation.launch(ctx)
		if err == nil {
			s.Input = fingerprint(req.URL)
		}
	} else {
		s, err = openSession()
	}
	if err != nil {
		return err
	}
	accepted := false
	defer func() {
		if !accepted && s.terminate != nil {
			s.terminate()
			f.s = nil
		}
	}()
	if opts.Path != s.Root || fingerprint(req.URL) != s.Input {
		return errScope
	}
	hash, data, err := source(req.URL)
	if err != nil || hash != s.Hash {
		return errScope
	}
	if current, err := s.current(ctx); err != nil || current != nil {
		return errScope
	}
	// The empty engine is ours even if the add response is lost to
	// cancellation. Close can then retire the scoped job without its files.
	f.s = s
	f.stats = model.Stats{}
	if f.manager.managed != nil && len(f.cachedInfo) > 0 {
		data = validatedExport(req.URL, f.cachedInfo)
	}
	if err = s.add(ctx, req.URL, data); err != nil {
		return err
	}
	if s.Recover {
		f.sourceBytes = data
	}
	accepted = true
	f.meta = &fetcher.FetcherMeta{Req: req, Opts: opts}
	return nil
}

func (f *Fetcher) ResolveTask(parent context.Context, req *base.Request, opts *base.Options) (retErr error) {
	defer func() {
		if retErr != nil {
			f.releaseEngine()
		}
	}()
	ctx, cancel := context.WithCancel(parent)
	f.cancelMu.Lock()
	f.cancel = cancel
	f.cancelMu.Unlock()
	defer func() { cancel(); f.cancelMu.Lock(); f.cancel = nil; f.cancelMu.Unlock() }()
	err := f.acquireForRun(ctx, req, opts)
	if err != nil {
		return err
	}
	tick := time.NewTicker(300 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-f.closed:
			return context.Canceled
		case <-tick.C:
		}
		f.op.Lock()
		if f.s == nil || ctx.Err() != nil {
			f.op.Unlock()
			return context.Canceled
		}
		j, err := f.s.current(ctx)
		if err == nil && j != nil {
			f.updatePeers(j)
			if j.Total > 0 && j.State != "metaDL" && j.State != "forcedMetaDL" {
				if !strings.HasPrefix(j.State, "stopped") {
					err = f.s.action(ctx, "stop", nil)
				} else {
					var files []member
					files, err = f.s.files(ctx)
					if err == nil && len(files) > 0 {
						if f.manager.managed != nil {
							err = f.verifyManaged(ctx)
						}
						if err == nil {
							err = f.publish(files, j.Total)
						}
						f.op.Unlock()
						return err
					}
				}
			}
		}
		f.op.Unlock()
		if err != nil {
			return err
		}
	}
}

func (f *Fetcher) publish(files []member, total int64) error {
	res := &base.Resource{Range: true, Hash: f.s.Hash}
	var sum int64
	for i, m := range files {
		if m.Index != i || m.Size < 0 || m.Size > total-sum || !filepath.IsLocal(m.Name) || path.Clean(m.Name) != m.Name || strings.Contains(m.Name, "\\") || m.Name == "." {
			return errScope
		}
		sum += m.Size
		name := m.Name
		if len(files) > 1 {
			folder, rel, ok := strings.Cut(name, "/")
			if !ok || i > 0 && res.Name != folder {
				return errScope
			}
			res.Name = folder
			name = rel
		}
		dir := path.Dir(name)
		if dir == "." {
			dir = ""
		}
		res.Files = append(res.Files, &base.FileInfo{Name: path.Base(name), Path: dir, Size: m.Size})
	}
	if sum != total {
		return errScope
	}
	if f.manager.managed != nil && len(f.meta.Opts.SelectFiles) > 0 {
		if len(f.meta.Opts.SelectFiles) != len(files) {
			return errScope
		}
		for i, sel := range f.meta.Opts.SelectFiles {
			if i != sel {
				return errScope
			}
		}
	}
	f.meta.Opts.InitSelectFiles(len(files))
	for _, i := range f.meta.Opts.SelectFiles {
		if i < 0 || i >= len(files) {
			return errScope
		}
	}
	res.CalcSize(f.meta.Opts.SelectFiles)
	f.meta.Res = res
	f.files = files
	f.stats.MetadataReady = true
	f.progress = make(fetcher.Progress, len(files))
	return nil
}

func (f *Fetcher) Start() (retErr error) {
	defer func() {
		if retErr != nil {
			f.releaseEngine()
		}
	}()
	f.op.Lock()
	defer f.op.Unlock()
	select {
	case <-f.closed:
		return context.Canceled
	default:
	}
	if f.foreign || f.s == nil || !f.stats.MetadataReady || f.meta.Opts.Path != f.s.Root || f.meta.Opts.Name != "" {
		return errScope
	}
	var skip []string
	for i := range f.files {
		if f.manager.managed == nil && !slices.Contains(f.meta.Opts.SelectFiles, i) {
			skip = append(skip, strconv.Itoa(i))
		}
	}
	ctx := context.Background()
	if len(skip) > 0 {
		if err := f.s.action(ctx, "filePrio", url.Values{"id": {strings.Join(skip, "|")}, "priority": {"0"}}); err != nil {
			return err
		}
		// Do not resume until qB has applied the complete selection.
		applied := false
		for range 30 {
			files, err := f.s.files(ctx)
			if err != nil || len(files) != len(f.files) {
				return errScope
			}
			applied = true
			for i, m := range files {
				if m.Index != i || m.Name != f.files[i].Name || m.Size != f.files[i].Size {
					return errScope
				}
				if (m.Priority > 0) != slices.Contains(f.meta.Opts.SelectFiles, i) {
					applied = false
				}
			}
			if applied {
				break
			}
			time.Sleep(50 * time.Millisecond)
		}
		if !applied {
			return errScope
		}
	}
	if err := f.s.action(ctx, "start", nil); err != nil {
		return err
	}
	f.recovery.changed = time.Now()
	f.recovery.stopping = time.Time{}
	f.recovery.reloading = time.Time{}
	f.started = true
	select {
	case f.wake <- struct{}{}:
	default:
	}
	return nil
}

func (f *Fetcher) Pause() error {
	f.CancelResolve()
	f.op.Lock()
	defer f.op.Unlock()
	f.started = false
	if f.s == nil {
		return nil
	}
	if f.s.terminate != nil {
		f.stopManagedLocked()
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := f.s.action(ctx, "stop", nil); err != nil {
		return err
	}
	for {
		j, err := f.s.current(ctx)
		if err != nil {
			return err
		}
		if j != nil && strings.HasPrefix(j.State, "stopped") {
			return nil
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(80 * time.Millisecond):
		}
	}
}

func (f *Fetcher) Close() error {
	f.CancelResolve()
	f.op.Lock()
	defer f.op.Unlock()
	select {
	case <-f.closed:
		return nil
	default:
		close(f.closed)
	}
	f.started = false
	if f.s == nil {
		return nil
	}
	if f.s.terminate != nil {
		f.stopManagedLocked()
		return nil
	}
	defer f.s.client.CloseIdleConnections()
	return f.s.action(context.Background(), "delete", url.Values{"deleteFiles": {"false"}})
}

func (f *Fetcher) updatePeers(j *job) {
	f.stats.ActivePeers = j.Seeds + j.Leech
	f.stats.TotalPeers = f.stats.ActivePeers
	f.stats.ConnectedSeeders = j.Seeds
}

func (f *Fetcher) sample() (bool, error) {
	f.op.Lock()
	defer f.op.Unlock()
	if !f.started {
		return false, nil
	}
	ctx := context.Background()
	j, err := f.s.current(ctx)
	if err != nil {
		return false, err
	}
	if j == nil {
		if !f.recovery.reloading.IsZero() && time.Since(f.recovery.reloading) < 12*time.Second {
			return false, nil
		}
		return false, errors.New("qBittorrent 任务已消失，请重新启动任务")
	}
	f.updatePeers(j)
	if f.s.Recover {
		if err := f.recover(ctx, j, time.Now()); err != nil {
			return false, err
		}
		f.stats.RetryingSource = !f.recovery.stopping.IsZero() || !f.recovery.reloading.IsZero()
	}
	done := j.Progress == 1 && j.Remaining == 0 && j.Size == f.meta.Res.Size && j.Completed >= j.Size
	if len(f.files) == 1 {
		f.progress[0] = min(j.Completed, f.files[0].Size)
	}
	if done || (len(f.files) > 1 && time.Since(f.lastList) >= time.Second) {
		f.lastList = time.Now()
		list, err := f.s.files(ctx)
		if err != nil || len(list) != len(f.files) {
			return false, errScope
		}
		for i, m := range list {
			if m.Index != i || m.Size != f.files[i].Size || m.Name != f.files[i].Name {
				return false, errScope
			}
			if f.manager.managed == nil && !slices.Contains(f.meta.Opts.SelectFiles, i) {
				continue
			}
			f.progress[i] = int64(m.Progress * float64(m.Size))
			if done {
				if m.Progress != 1 {
					return false, nil
				}
				filename := filepath.Join(f.s.Root, m.Name)
				actual, e := filepath.EvalSymlinks(filename)
				if e != nil || actual != filename {
					return false, errScope
				}
				st, e := os.Lstat(filename)
				if e != nil || !st.Mode().IsRegular() || st.Size() != m.Size {
					return false, errScope
				}
			}
		}
	}
	if done {
		switch j.State {
		case "uploading", "stalledUP", "queuedUP", "forcedUP", "stoppedUP":
			if err := f.s.action(ctx, "stop", nil); err != nil {
				return false, err
			}
			f.started = false
			f.stopManagedLocked()
			return true, nil
		}
	}
	return false, nil
}

// Paused and queued tasks sleep without a ticker. qB publishes progress
// roughly every 300 ms. Read multi-file detail at most once a second.
func (f *Fetcher) Wait() error {
	var poll <-chan time.Time
	timer := time.NewTimer(time.Hour)
	timer.Stop()
	defer timer.Stop()
	for {
		select {
		case <-f.closed:
			return context.Canceled
		case <-f.wake:
		case <-poll:
		}
		done, err := f.sample()
		if done || err != nil {
			if err != nil {
				f.releaseEngine()
			}
			return err
		}
		f.op.Lock()
		active := f.started
		f.op.Unlock()
		poll = nil
		if active {
			timer.Reset(350 * time.Millisecond)
			poll = timer.C
		}
	}
}
