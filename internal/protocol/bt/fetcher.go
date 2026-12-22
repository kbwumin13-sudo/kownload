package bt

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/GopeedLab/gopeed/internal/controller"
	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/internal/transfer"
	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/GopeedLab/gopeed/pkg/protocol/bt"
	"github.com/GopeedLab/gopeed/pkg/util"
	"github.com/anacrolix/dht/v2"
	analog "github.com/anacrolix/log"
	"github.com/anacrolix/torrent"
	"github.com/anacrolix/torrent/metainfo"
	"github.com/anacrolix/torrent/storage"
)

var (
	lock         sync.Mutex
	clients      = make(map[string]*proxyClient)
	torrentRefs  = make(map[*torrent.Torrent]*torrentRef)
	dhtBootstrap recentDHTBootstrap
	// configureClient lets tests keep every client this package creates off
	// the network. Production leaves it nil.
	configureClient func(*torrent.ClientConfig)
)

// resolveTimeout bounds only the interactive resolve behind the create panel,
// so a magnet nobody seeds cannot spin there forever. Created tasks and seeding
// wait for metadata until they are paused, deleted or shut down.
var resolveTimeout = 45 * time.Second

var errMetadataNotReady = errors.New("种子信息尚未就绪")
var errInvalidInfoHash = errors.New("磁力链接或种子文件缺少有效哈希")
var errMismatchedV2InfoHash = errors.New("种子元数据与磁力链接的完整 v2 哈希不匹配")

type metadataResolveError struct{ cause error }

func (e *metadataResolveError) Error() string {
	if errors.Is(e.cause, context.DeadlineExceeded) {
		return "获取种子信息超时，请检查网络或稍后重试"
	}
	return "已取消获取种子信息"
}

func (e *metadataResolveError) Unwrap() error { return e.cause }

type torrentRef struct {
	count           int
	owned           bool
	pathStorage     *pathStorage
	client          *proxyClient
	trackerHash     metainfo.Hash
	trackerAttempts *trackerCounters
}

type proxyClient struct {
	*torrent.Client
	peers           *peerObservation
	trackerAttempts *sync.Map
	policy          string
	dataDir         string
	listenPort      int
	cancel          context.CancelFunc
}

type Fetcher struct {
	hints  *routingHints
	ctl    *controller.Controller
	config *config

	torrent *torrent.Torrent
	meta    *fetcher.FetcherMeta
	data    *fetcherData

	discoveryQueued atomic.Bool
	torrentReady    atomic.Bool
	waitReady       chan struct{} // guarded by opMu, allocated only for an early Wait
	torrentUpload   atomic.Bool
	torrentDropCtx  context.Context
	torrentDropFunc func()
	uploadDoneCh    chan any
	opMu            sync.Mutex
	closeOnce       sync.Once
	publicSearch    bool
	publicTrackers  [][]string
	pendingTrackers [][]string         // original trackers take priority until privacy is known
	trackerAttempts *trackerCounters   // protected by opMu
	peerAttempts    *peerCounters      // protected by opMu
	heldTorrent     *torrent.Torrent   // protected by opMu; references use the global lock
	expectedV2Hash  *[sha256.Size]byte // protected by opMu
	resolveMu       sync.Mutex
	resolveCancel   context.CancelFunc
	seedMu          sync.Mutex   // guards data.SeedBytes and data.SeedTime, updated by doUpload
	pathStorage     *pathStorage // opted in before any native acquisition
	pathOwner       string
	pathSelection   []int // effective frozen selection, independent of raw empty=all options
}

func (f *Fetcher) Setup(ctl *controller.Controller) {
	f.ctl = ctl
	if f.meta == nil {
		f.meta = &fetcher.FetcherMeta{}
	}
	if f.data == nil {
		f.data = &fetcherData{}
	}
	f.uploadDoneCh = make(chan any, 1)
	f.torrentDropCtx, f.torrentDropFunc = context.WithCancel(context.Background())
	f.ctl.GetConfig(&f.config)
	return
}

// clientLocked must be called under lock, together with AddTorrentSpec.
func (f *Fetcher) clientLocked(policy string, requestProxy *base.RequestProxy) (*proxyClient, error) {
	if requestProxy != nil && requestProxy.Mode == base.RequestProxyModeCustom && requestProxy.ToHandler() == nil {
		return nil, errors.New("BT 自定义代理缺少协议或地址")
	}
	if client := clients[policy]; client != nil {
		return client, nil
	}

	cfg := torrent.NewDefaultClientConfig()
	cfg.ConfigureAnacrolixDhtServer = dhtBootstrap.configure
	if policy == "" && f.hints != nil {
		hints := f.hints
		cfg.OnDHTResponder = hints.remember
		cfg.ConfigureAnacrolixDhtServer = func(c *dht.ServerConfig) { dhtBootstrap.configureWithHints(c, hints) }
	}
	cfg.Seed = true
	cfg.Bep20 = "-KW" + bep20Version(base.Version) + "-"
	cfg.ExtendedHandshakeClientVersion = "kownload " + base.Version
	cfg.ListenPort = f.config.ListenPort
	for _, client := range clients {
		if cfg.ListenPort == client.listenPort {
			// Only one client can bind the configured incoming port.
			cfg.ListenPort = 0
			break
		}
	}
	if policy == "" {
		// Trackers, web seeds and metainfo sources share this client. Read the
		// current global route even when an older torrent still holds it open.
		getProxy := f.ctl.GetProxy
		cfg.HTTPProxy = func(req *http.Request) (*url.URL, error) {
			if proxy := getProxy(nil); proxy != nil {
				return proxy(req)
			}
			return nil, nil
		}
	} else {
		cfg.HTTPProxy = requestProxy.ToHandler()
	}
	dnsResolver := &DnsCacheResolver{RefreshTimeout: 5 * time.Minute}
	cfg.TrackerDialContext = dnsResolver.DialContext
	if configureClient != nil {
		configureClient(cfg)
	}
	// Replace the outbound dialers while retaining the same listeners and DHT sockets.
	wrapPeerDialers := cfg.DialForPeerConns
	if wrapPeerDialers {
		cfg.DialForPeerConns = false
	}
	// Every task sets its own storage. The unused default must not open a
	// competing piece database when another proxy policy needs a client.
	cfg.DefaultStorage = storage.NewFileOpts(storage.NewFileClientOpts{ClientBaseDir: cfg.DataDir})
	attempts := new(sync.Map)
	if cfg.Logger.IsZero() {
		cfg.Logger = analog.Default
	}
	if cfg.Slogger == nil {
		cfg.Slogger = cfg.Logger.Slogger()
	}
	cfg.Slogger = slog.New(trackerLog{Handler: cfg.Slogger.Handler(), active: attempts})
	native, err := torrent.NewClient(cfg)
	if err != nil {
		return nil, err
	}

	peers := new(peerObservation)
	if wrapPeerDialers {
		proxyHostnames := true
		for _, listener := range native.Listeners() {
			if dialer, ok := listener.(torrent.Dialer); ok {
				useForHostnames := proxyHostnames && strings.HasPrefix(dialer.DialerNetwork(), "tcp")
				native.AddDialer(peerProxyDialer{Dialer: dialer, proxy: cfg.HTTPProxy, proxyHostnames: useForHostnames, observation: peers})
				if useForHostnames {
					proxyHostnames = false
				}
			}
		}
	}

	ctx, cancel := context.WithCancel(context.Background())
	client := &proxyClient{Client: native, peers: peers, trackerAttempts: attempts, policy: policy, dataDir: cfg.DataDir, listenPort: cfg.ListenPort, cancel: cancel}
	clients[policy] = client
	go dnsResolver.Run(ctx)
	return client, nil
}

func (f *Fetcher) Resolve(req *base.Request, opts *base.Options) error {
	return f.ResolveContext(context.Background(), req, opts)
}

// ResolveContext is the interactive resolve: it gives up after resolveTimeout.
func (f *Fetcher) ResolveContext(parent context.Context, req *base.Request, opts *base.Options) error {
	ctx, cancel := context.WithTimeout(parent, resolveTimeout)
	defer cancel()
	return f.resolve(ctx, cancel, req, opts, false)
}

// ResolveTask resolves a created task, such as a magnet added for direct
// download. Finding a peer that has the metadata can take minutes, so there is
// no deadline: Pause (ctx or CancelResolve) and Delete (Close) end the wait.
func (f *Fetcher) ResolveTask(parent context.Context, req *base.Request, opts *base.Options) error {
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	return f.resolve(ctx, cancel, req, opts, true)
}

func (f *Fetcher) resolve(ctx context.Context, cancel context.CancelFunc, req *base.Request, opts *base.Options, background bool) error {
	f.setResolveCancel(cancel)
	defer f.setResolveCancel(nil)
	var turn *metadataGate
	if background {
		var err error
		turn, err = f.discoveryTurn(ctx, req)
		if err != nil {
			return err
		}
	}
	f.opMu.Lock()
	f.meta.Req = req
	f.meta.Opts = opts
	if f.meta.Opts == nil {
		f.meta.Opts = &base.Options{}
	}
	t, err := f.acquireLocked(ctx, req)
	f.opMu.Unlock()
	if err != nil {
		if turn != nil {
			turn.leave()
		}
		return err
	}
	return f.awaitInfo(ctx, t, turn, f.updateRes)
}

// PrepareContext restores a task whose metadata is already persisted. A magnet
// task fetches its info from peers again, without a deadline.
func (f *Fetcher) PrepareContext(parent context.Context, req *base.Request, opts *base.Options) error {
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	f.setResolveCancel(cancel)
	defer f.setResolveCancel(nil)
	if f.torrentReady.Load() {
		return nil
	}
	turn, err := f.discoveryTurn(ctx, req)
	if err != nil {
		return err
	}
	f.opMu.Lock()
	if f.torrentReady.Load() || f.torrentDropCtx.Err() != nil {
		f.opMu.Unlock()
		if turn != nil {
			turn.leave()
		}
		return f.torrentDropCtx.Err()
	}
	f.meta.Req = req
	f.meta.Opts = opts
	t, err := f.acquireLocked(ctx, req)
	f.opMu.Unlock()
	if err != nil {
		if turn != nil {
			turn.leave()
		}
		return err
	}
	return f.awaitInfo(ctx, t, turn, nil)
}

func (f *Fetcher) Start() (err error) {
	f.opMu.Lock()
	defer f.opMu.Unlock()
	if f.torrentDropCtx.Err() != nil {
		return context.Canceled
	}
	// The downloader resolves or prepares first, without its task locks. Start
	// runs under those locks, so it must never wait for peers.
	if !f.torrentReady.Load() {
		return errMetadataNotReady
	}
	if f.pathStorage != nil {
		if err := f.pathStorage.ready(); err != nil {
			return err
		}
	}

	files := f.torrent.Files()
	if f.pathStorage != nil {
		if len(f.pathSelection) == 0 {
			return transfer.ErrLayoutStorageHeld
		}
		if len(f.data.Progress) != len(f.pathSelection) {
			f.data.Progress = make(fetcher.Progress, len(f.pathSelection))
		}
		if len(f.pathSelection) == len(files) {
			f.torrent.DownloadAll()
		} else {
			for _, index := range f.pathSelection {
				files[index].Download()
			}
		}
		f.torrent.AllowDataDownload()
		go f.doUpload(false)
		return nil
	}
	// If the user does not specify the file to download, all files will be downloaded by default
	if f.data.Progress == nil {
		if len(f.meta.Opts.SelectFiles) == 0 {
			f.meta.Opts.SelectFiles = make([]int, len(files))
			for i := range files {
				f.meta.Opts.SelectFiles[i] = i
			}
		}
		f.data.Progress = make(fetcher.Progress, len(f.meta.Opts.SelectFiles))
	}
	if len(f.meta.Opts.SelectFiles) == len(files) {
		f.torrent.DownloadAll()
	} else {
		for _, selectIndex := range f.meta.Opts.SelectFiles {
			file := files[selectIndex]
			file.Download()
		}
	}
	f.torrent.AllowDataDownload()
	go f.doUpload(false)
	return
}

func (f *Fetcher) Pause() (err error) {
	f.opMu.Lock()
	defer f.opMu.Unlock()
	if f.heldTorrent != nil {
		f.torrent.DisallowDataDownload()
	}
	return
}

func (f *Fetcher) setResolveCancel(cancel context.CancelFunc) {
	f.resolveMu.Lock()
	f.resolveCancel = cancel
	f.resolveMu.Unlock()
}

func (f *Fetcher) CancelResolve() {
	f.resolveMu.Lock()
	defer f.resolveMu.Unlock()
	if f.resolveCancel != nil {
		f.resolveCancel()
	}
}

func (f *Fetcher) Close() (err error) {
	f.closeOnce.Do(func() {
		if f.torrentDropFunc != nil {
			f.torrentDropFunc()
		}
		if f.uploadDoneCh != nil {
			close(f.uploadDoneCh)
		}
	})
	f.opMu.Lock()
	defer f.opMu.Unlock()
	return f.releaseTorrent()
}

// releaseTorrent only drops the last reference created by our shared client.
// Another resolver or an existing task can hold the same Torrent pointer.
func (f *Fetcher) releaseTorrent() error {
	lock.Lock()
	defer lock.Unlock()
	if f.heldTorrent == nil {
		return nil
	}
	err := releaseTorrentRefLocked(f.heldTorrent)
	f.heldTorrent = nil
	f.publicTrackers = nil
	f.pendingTrackers = nil
	f.publicSearch = false
	f.peerAttempts = nil
	f.expectedV2Hash = nil
	return err
}

func releaseTorrentRefLocked(t *torrent.Torrent) error {
	if ref := torrentRefs[t]; ref != nil {
		ref.count--
		if ref.count == 0 {
			delete(torrentRefs, t)
			ref.client.trackerAttempts.Delete(ref.trackerHash)
			if ref.owned {
				t.Drop()
			}
			return closeEmptyClientLocked(ref.client)
		}
	}
	return nil
}

func (f *Fetcher) Meta() *fetcher.FetcherMeta {
	return f.meta
}

func (f *Fetcher) Stats() any {
	f.opMu.Lock()
	defer f.opMu.Unlock()
	f.seedMu.Lock()
	seedBytes, seedTime := f.data.SeedBytes, f.data.SeedTime
	f.seedMu.Unlock()
	result := &bt.Stats{
		MetadataReady:   f.meta.Res != nil,
		DiscoveryQueued: f.discoveryQueued.Load(),
		SeedBytes:       seedBytes,
		SeedRatio:       f.seedRadio(),
		SeedTime:        seedTime,
	}
	native := f.heldTorrent
	if native == nil {
		return result
	}
	if f.trackerAttempts != nil {
		snapshot := f.trackerAttempts.snapshot()
		result.TrackerAnnounces = &snapshot
	}
	if f.peerAttempts != nil {
		snapshot := f.peerAttempts.snapshot()
		result.PeerAttempts = &snapshot
	}
	result.MetadataReady = false
	select {
	case <-native.GotInfo():
		result.MetadataReady = true
	default:
	}
	stats := native.Stats()
	activity := native.PayloadActivity()
	result.ExtraDHTLookups = activity.ExtraDHTLookups
	result.DHTReplies = &activity.DHTReplies
	result.DHTCandidates = &activity.DHTCandidates
	if !result.MetadataReady {
		result.PublicSearch = f.publicSearch
		if !f.publicSearch && !result.DiscoveryQueued {
			result.PublicTrackerCount = len(f.publicTrackers)
		}
	}
	result.RecentPeers = &activity.RecentPeers
	result.TrackerPeers = &activity.Trackers
	result.DHTPeers = &activity.DHT
	result.PEXPeers = &activity.PEX
	result.RetryingSource = activity.Retrying
	result.IdlePayload = activity.IdlePayload
	result.RedundantBytes = &activity.RedundantBytes
	if !activity.LastPayload.IsZero() {
		seconds := int64(time.Since(activity.LastPayload) / time.Second)
		result.LastPayloadSeconds = &seconds
	}
	useful, wasted := stats.BytesReadUsefulData.Int64(), stats.ChunksReadWasted.Int64()
	result.UsefulBytes, result.WastedChunks = &useful, &wasted
	result.TotalPeers = stats.TotalPeers
	result.ActivePeers = stats.ActivePeers
	result.ConnectedSeeders = stats.ConnectedSeeders
	result.PendingPeers = stats.PendingPeers
	result.ConnectingPeers = stats.HalfOpenPeers
	if result.MetadataReady {
		total := int(native.NumPieces())
		available := activity.Available
		// The pending bitmap combines the selections of all references.
		lock.Lock()
		ref := torrentRefs[native]
		exclusive := ref != nil && ref.count == 1
		lock.Unlock()
		if exclusive && f.torrentReady.Load() && activity.Uncovered > 0 {
			result.UncoveredPieces = &activity.Uncovered
		}
		result.SegmentMap = torrentSegmentMap(native, total, stats.PiecesComplete)
		verified := stats.PiecesComplete
		if result.SegmentMap != nil {
			// Detailed runs are sampled separately from the native gauges.
			verified = 0
			for _, segment := range result.SegmentMap.Segments {
				verified += int(segment.Downloaded)
			}
		}
		result.TotalPieces, result.VerifiedPieces, result.AvailablePieces = &total, &verified, &available
	}
	return result
}

func (f *Fetcher) Progress() fetcher.Progress {
	if f.pathStorage != nil {
		return f.pathProgress()
	}
	if !f.torrentReady.Load() {
		return f.data.Progress
	}
	for i := range f.data.Progress {
		selectIndex := f.meta.Opts.SelectFiles[i]
		file := f.torrent.Files()[selectIndex]
		f.data.Progress[i] = file.BytesCompleted()
	}
	return f.data.Progress
}

func (f *Fetcher) Wait() (err error) {
	if f.pathStorage != nil {
		return f.BindRunWait(context.Background())()
	}
	// The downloader may start Wait before the magnet has a Torrent. Subscribe
	// when resolution finishes as well, keeping the tick for partial selections
	// and stores still finishing their hash transition.
	var complete, ready <-chan struct{}
	subscribe := func() {
		f.opMu.Lock()
		defer f.opMu.Unlock()
		if f.torrentReady.Load() && f.torrent != nil {
			complete = f.torrent.Complete().On()
			ready = nil
		} else {
			if f.waitReady == nil {
				f.waitReady = make(chan struct{})
			}
			ready = f.waitReady
			complete = nil
		}
	}
	subscribe()
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for {
		select {
		case <-f.torrentDropCtx.Done():
			return nil
		case <-ready:
			subscribe()
			continue
		case <-complete:
			complete = nil
		case <-tick.C:
		}
		if done, err := f.finishLegacyDownload(); done || err != nil {
			return err
		}
	}
}

func (f *Fetcher) finishLegacyDownload() (bool, error) {
	f.opMu.Lock()
	defer f.opMu.Unlock()
	if !f.torrentReady.Load() || f.torrentDropCtx.Err() != nil {
		return false, f.torrentDropCtx.Err()
	}
	files := f.torrent.Files()
	selection := f.meta.Opts.SelectFiles
	if !selectedPiecesComplete(files, selection) {
		return false, nil
	}
	// Piece hashes only cover the extents declared in the torrent. A reused
	// .part file can have bytes beyond its last extent even if every hash passes.
	for _, index := range selection {
		file := files[index]
		relative := file.Path()
		if f.torrent.Info().BestName() == metainfo.NoName {
			relative = strings.TrimPrefix(relative, metainfo.NoName+"/")
		}
		stat, err := os.Stat(filepath.Join(f.meta.Opts.Path, filepath.FromSlash(relative)))
		if err != nil {
			return false, fmt.Errorf("读取 BT 成品失败: %w", err)
		}
		if stat.Size() != file.Length() {
			return false, fmt.Errorf("BT 文件 %q 大小与种子不符（实际 %d 字节，应为 %d 字节），请换一个空目录重试", file.DisplayPath(), stat.Size(), file.Length())
		}
	}
	for i, file := range files {
		if !slices.Contains(selection, i) {
			util.SafeRemove(filepath.Join(f.meta.Opts.Path, f.meta.Res.Name, file.Path()))
		}
	}
	return true, nil
}

func (f *Fetcher) isDone() bool {
	f.opMu.Lock()
	defer f.opMu.Unlock()
	if !f.torrentReady.Load() || f.meta.Opts == nil {
		return false
	}
	selection := f.meta.Opts.SelectFiles
	if f.pathStorage != nil {
		selection = f.pathSelection
	}
	return selectedPiecesComplete(f.torrent.Files(), selection)
}

func selectedPiecesComplete(files []*torrent.File, selection []int) bool {
	if len(selection) == 0 {
		return false
	}
	for _, index := range selection {
		file := files[index]
		if file.BytesCompleted() < file.Length() {
			return false
		}
	}
	// BytesCompleted includes written chunks that may still fail their hash.
	for _, index := range selection {
		for _, piece := range files[index].State() {
			if !piece.Ok || !piece.Complete || piece.Hashing || piece.QueuedForHash || piece.Marking {
				return false
			}
		}
	}
	return true
}

// Patch modifies the BT task settings.
// Invalid file indices are silently ignored.
func (f *Fetcher) Patch(req *base.Request, opts *base.Options) error {
	if opts == nil {
		return nil
	}
	f.opMu.Lock()
	defer f.opMu.Unlock()
	if f.pathStorage != nil && f.meta.Res != nil && opts.SelectFiles != nil && !sameFrozenSelection(f.meta.Opts.SelectFiles, opts.SelectFiles, len(f.meta.Res.Files)) {
		return transfer.ErrLayoutStorageHeld
	}

	if opts.SelectFiles != nil {
		selectFiles := opts.SelectFiles

		// Get file count from resource metadata
		fileCount := 0
		if f.meta.Res != nil {
			fileCount = len(f.meta.Res.Files)
		}

		// Filter out invalid indices (silently ignore)
		validSelectFiles := make([]int, 0, len(selectFiles))
		for _, idx := range selectFiles {
			if idx >= 0 && idx < fileCount {
				validSelectFiles = append(validSelectFiles, idx)
			}
		}

		if f.torrent != nil {
			files := f.torrent.Files()

			// Cancel all current file downloads first
			f.torrent.CancelPieces(0, f.torrent.NumPieces())

			// Apply new file selection
			if len(validSelectFiles) == len(files) {
				f.torrent.DownloadAll()
			} else {
				for _, selectIndex := range validSelectFiles {
					file := files[selectIndex]
					file.Download()
				}
			}
		}

		f.meta.Opts.SelectFiles = validSelectFiles
		// Recalculate the resource size based on new selection
		if f.meta.Res != nil {
			f.meta.Res.CalcSize(validSelectFiles)
		}
		// Reset progress tracking for new file selection
		f.data.Progress = make(fetcher.Progress, len(validSelectFiles))
	}

	return nil
}

func (f *Fetcher) updateRes() {
	info := f.torrent.Info()
	hash := f.torrent.InfoHash().String()
	if !info.HasV1() {
		// Peer discovery uses the short hash. Task metadata keeps the full
		// BEP 52 identity so it can be compared with the original magnet.
		hash = fmt.Sprintf("%x", sha256.Sum256(f.torrent.Metainfo().InfoBytes))
	}
	res := &base.Resource{
		Range: true,
		Files: make([]*base.FileInfo, len(f.torrent.Files())),
		Hash:  hash,
	}
	// Directory torrent
	if f.pathStorage != nil || info.HasV2() {
		if info.IsDir() {
			res.Name = f.torrent.Name()
		}
	} else if info.Length == 0 {
		res.Name = f.torrent.Name()
	}
	for i, file := range f.torrent.Files() {
		res.Files[i] = &base.FileInfo{
			Name: filepath.Base(file.DisplayPath()),
			Path: util.Dir(file.DisplayPath()),
			Size: file.Length(),
		}
	}
	res.CalcSize(nil)
	f.meta.Res = res
	if f.meta.Opts != nil {
		f.meta.Opts.InitSelectFiles(len(res.Files))
	}
}

// Upload resumes seeding a finished task. A magnet task fetches its info from
// peers again; that wait has no deadline and runs in the background, because
// the downloader calls Upload while holding the task's locks. Close or client
// shutdown ends it.
func (f *Fetcher) Upload() error {
	f.opMu.Lock()
	defer f.opMu.Unlock()
	t, err := f.acquireLocked(f.torrentDropCtx, f.meta.Req)
	if err != nil {
		return err
	}
	go func() {
		if f.awaitInfo(f.torrentDropCtx, t, nil, nil) == nil {
			f.doUpload(true)
		}
	}()
	return nil
}

func (f *Fetcher) doUpload(fromUpload bool) {
	if !f.torrentUpload.CompareAndSwap(false, true) {
		return
	}

	// Check and update seed data
	f.seedMu.Lock()
	lastData := &fetcherData{
		SeedBytes: f.data.SeedBytes,
		SeedTime:  f.data.SeedTime,
	}
	f.seedMu.Unlock()
	var doneTime int64 = 0
	for {
		select {
		case <-f.torrentDropCtx.Done():
			return
		case <-time.After(time.Second):
			if !f.torrentReady.Load() {
				continue
			}

			stats := f.torrentStats()
			f.seedMu.Lock()
			f.data.SeedBytes = lastData.SeedBytes + stats.BytesWrittenData.Int64()
			f.seedMu.Unlock()

			// Check is download complete, if not don't check and stop seeding
			if !fromUpload && !f.isDone() {
				continue
			}
			if doneTime == 0 {
				doneTime = time.Now().Unix()
			}
			seedTime := lastData.SeedTime + time.Now().Unix() - doneTime
			f.seedMu.Lock()
			f.data.SeedTime = seedTime
			f.seedMu.Unlock()

			// If the seed forever is true, keep seeding
			if f.config.SeedKeep {
				continue
			}

			// If the seed ratio is reached, stop seeding
			if f.config.SeedRatio > 0 {
				seedRadio := f.seedRadio()
				if seedRadio >= f.config.SeedRatio {
					f.Close()
					break
				}
			}

			// If the seed time is reached, stop seeding
			if f.config.SeedTime > 0 {
				if seedTime >= f.config.SeedTime {
					f.Close()
					break
				}
			}
		}
	}
}

// Get torrent stats maybe panic, see https://github.com/anacrolix/torrent/issues/972
func (f *Fetcher) torrentStats() torrent.TorrentStats {
	defer func() {
		if r := recover(); r != nil {
			// ignore panic
		}
	}()

	return f.torrent.Stats()
}

func (f *Fetcher) UploadedBytes() int64 {
	f.seedMu.Lock()
	defer f.seedMu.Unlock()
	return f.data.SeedBytes
}

func (f *Fetcher) WaitUpload() (err error) {
	<-f.uploadDoneCh
	return nil
}

// acquireLocked adds req's torrent to the shared client and takes this
// fetcher's reference to it. The caller holds opMu; waiting for the metadata
// is left to awaitInfo.
func (f *Fetcher) acquireLocked(ctx context.Context, req *base.Request) (t *torrent.Torrent, err error) {
	defer func() {
		if errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
			err = &metadataResolveError{cause: err}
		}
	}()
	if err = ctx.Err(); err != nil {
		return
	}
	if f.torrentDropCtx.Err() != nil {
		return nil, context.Canceled
	}
	if err = base.ParseReqExtra[bt.ReqExtra](req); err != nil {
		return
	}
	schema := util.ParseSchema(req.URL)
	privateTorrent := false
	var spec *torrent.TorrentSpec
	if schema == "MAGNET" {
		spec, err = torrent.TorrentSpecFromMagnetUri(req.URL)
		if err != nil {
			return
		}
		if len(f.data.Supplement) > 0 {
			supplied, e := checkedSupplement(f.data.Supplement, spec)
			if e != nil {
				return nil, e
			}
			spec.InfoBytes, spec.PieceLayers = supplied.InfoBytes, supplied.PieceLayers
			info, _ := supplied.UnmarshalInfo()
			privateTorrent = info.Private != nil && *info.Private
		} else if len(f.data.ResumeMetadata) != 0 && !resumeMetadata(f.data.ResumeMetadata, spec) {
			// Corruption or a changed magnet must not prevent a fresh lookup.
			f.seedMu.Lock()
			f.data.ResumeMetadata = nil
			f.seedMu.Unlock()
		}
	} else {
		var reader io.Reader
		if schema == "FILE" {
			fileURL, parseErr := url.Parse(req.URL)
			if parseErr != nil || fileURL.Path == "" {
				return nil, errors.New("无效的种子文件路径")
			}
			if fileURL.Host != "" && !strings.EqualFold(fileURL.Host, "localhost") {
				return nil, errors.New("种子文件链接必须指向本地文件")
			}
			filePath := fileURL.Path
			if runtime.GOOS == "windows" {
				if drive := strings.TrimLeft(filePath, "/"); filepath.VolumeName(drive) != "" {
					filePath = drive
				}
			}
			filePath = filepath.FromSlash(filePath)
			reader, err = os.Open(filePath)
			if err != nil {
				return
			}
			defer reader.(io.Closer).Close()
		} else if schema == "DATA" {
			_, data := util.ParseDataUri(req.URL)
			reader = bytes.NewBuffer(data)
		} else {
			reader, err = os.Open(req.URL)
			if err != nil {
				return
			}
			defer reader.(io.Closer).Close()
		}

		var metaInfo *metainfo.MetaInfo
		metaInfo, err = metainfo.Load(reader)
		// Hotfix for https://github.com/anacrolix/torrent/issues/992, ignore "expected EOF" error
		// TODO remove this after the issue is fixed
		if err != nil && !strings.Contains(err.Error(), "expected EOF") {
			return nil, err
		}

		info, er := metaInfo.UnmarshalInfo()
		if er != nil {
			return nil, er
		}

		if info.Private != nil && *info.Private {
			privateTorrent = true
		}
		spec, err = torrent.TorrentSpecFromMetaInfoErr(metaInfo)
		if err != nil {
			return
		}
	}
	if spec.InfoHash.IsZero() && !spec.InfoHashV2.Ok {
		return nil, errInvalidInfoHash
	}
	seenTrackers := make(map[string]struct{})
	spec.Trackers = validTrackerTiers(spec.Trackers, seenTrackers)
	// Serialize client creation, acquisition and final release. A timeout must
	// never drop a torrent which another fetcher acquired in the meantime.
	lock.Lock()
	t, err = f.addTorrentLocked(spec, req.Proxy)
	lock.Unlock()
	if err != nil {
		return nil, err
	}

	// Magnets with an original tracker can be private. Wait for the
	// metadata before adding subscriptions. Trackerless magnets retain
	// their original discovery policy.
	f.publicTrackers = nil
	f.publicSearch = false
	f.pendingTrackers = nil
	if !privateTorrent {
		extra := f.externalTrackers(req, seenTrackers)
		if schema == "MAGNET" && len(spec.Trackers) > 0 {
			f.pendingTrackers = extra
			f.publicTrackers = publicTrackerChoices(extra)
		} else if len(extra) > 0 {
			if schema == "MAGNET" && t.Info() == nil && req.Extra == nil {
				extra = mixTrackerTransports(extra)
			}
			t.AddTrackers(extra)
		}
	}
	return t, nil
}

func (f *Fetcher) addTorrentLocked(spec *torrent.TorrentSpec, requestProxy *base.RequestProxy) (*torrent.Torrent, error) {
	policy := requestProxy.PolicyID()
	primaryHash := spec.InfoHash
	if primaryHash.IsZero() {
		primaryHash = *spec.InfoHashV2.Value.ToShort()
	}
	// Keep the single writer per infohash guarantee when two tasks choose
	// different proxy routes. Reusing the other route would bypass the choice.
	for otherPolicy, other := range clients {
		if otherPolicy == policy {
			continue
		}
		if _, exists := other.Torrent(primaryHash); exists {
			return nil, transfer.ErrLayoutStorageHeld
		}
		if spec.InfoHashV2.Ok {
			if _, exists := other.Torrent(*spec.InfoHashV2.Value.ToShort()); exists {
				return nil, transfer.ErrLayoutStorageHeld
			}
		}
	}
	client, err := f.clientLocked(policy, requestProxy)
	if err != nil {
		return nil, err
	}
	downloadPath := f.meta.Opts.Path
	if f.pathStorage != nil {
		spec.Storage = f.pathStorage
	} else {
		spec.Storage = storage.NewFileOpts(storage.NewFileClientOpts{
			ClientBaseDir: client.dataDir,
			TorrentDirMaker: func(baseDir string, info *metainfo.Info, infoHash metainfo.Hash) string {
				return downloadPath
			},
		})
	}
	counters, existing := client.trackerAttempts.LoadOrStore(primaryHash, new(trackerCounters))
	// Bind before AddTorrentSpec can initiate any outbound connections.
	peers := client.peers.bind(f.peerAttempts, primaryHash)
	t, added, err := client.AddTorrentSpec(spec)
	if err != nil {
		if !existing {
			client.trackerAttempts.Delete(primaryHash)
		}
		_ = closeEmptyClientLocked(client)
		return nil, err
	}
	ref := torrentRefs[t]
	// A shared torrent owns one storage object. Never adopt a legacy/different
	// task's file client (or let legacy creation adopt a D6 writer) by infohash.
	if !added && (ref == nil && f.pathStorage != nil || ref != nil && ref.pathStorage != f.pathStorage) {
		if !existing {
			client.trackerAttempts.Delete(primaryHash)
		}
		return nil, transfer.ErrLayoutStorageHeld
	}
	if ref == nil {
		ref = &torrentRef{owned: added, pathStorage: f.pathStorage, client: client, trackerHash: primaryHash, trackerAttempts: counters.(*trackerCounters)}
		torrentRefs[t] = ref
	} else if ref.trackerHash != primaryHash {
		if !existing {
			client.trackerAttempts.Delete(primaryHash)
		}
	}
	ref.count++
	if !added {
		t.SetMetadataDialingPaused(false)
	}
	// Acquire first: a repeated resolve/upload of the same hash must retain
	// its metadata even if this fetcher was previously the only owner.
	_ = releaseTorrentRefLocked(f.heldTorrent)
	f.torrentReady.Store(false)
	f.heldTorrent = t
	f.trackerAttempts = ref.trackerAttempts
	f.peerAttempts = peers
	f.expectedV2Hash = nil
	if spec.InfoHashV2.Ok {
		hash := [sha256.Size]byte(spec.InfoHashV2.Value)
		f.expectedV2Hash = &hash
	}
	f.torrent = t
	return t, nil
}

func (f *Fetcher) externalTrackers(req *base.Request, seen map[string]struct{}) [][]string {
	var trackers [][]string
	if req.Extra != nil {
		for _, tracker := range req.Extra.(*bt.ReqExtra).Trackers {
			trackers = append(trackers, []string{tracker})
		}
	}
	for _, tracker := range f.config.Trackers {
		trackers = append(trackers, []string{tracker})
	}
	return validTrackerTiers(trackers, seen)
}

func validTrackerTiers(tiers [][]string, seen map[string]struct{}) [][]string {
	var validated [][]string
	for _, tier := range tiers {
		var group []string
		for _, raw := range tier {
			tracker := strings.TrimSpace(raw)
			if _, exists := seen[tracker]; exists {
				continue
			}
			u, err := url.Parse(tracker)
			if err != nil || u.Hostname() == "" || u.User != nil {
				continue
			}
			switch u.Scheme {
			case "udp", "udp4", "udp6", "http", "https", "ws", "wss":
				seen[tracker] = struct{}{}
				group = append(group, tracker)
			}
		}
		if len(group) > 0 {
			validated = append(validated, group)
		}
	}
	return validated
}

// awaitInfo waits for t's metadata without holding opMu, so Pause, Close and
// Start never queue behind a slow magnet; peers found meanwhile stay with t.
// On success ready runs under opMu before the fetcher is marked ready, so
// Wait and Progress never see half-written metadata. On failure this
// fetcher's reference is released.
func (f *Fetcher) awaitInfo(ctx context.Context, t *torrent.Torrent, turn *metadataGate, ready func()) (err error) {
	defer func() {
		if errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
			err = &metadataResolveError{cause: err}
		}
	}()
	turn.wait(ctx, f.torrentDropCtx.Done(), t, &f.discoveryQueued)
	f.opMu.Lock()
	defer f.opMu.Unlock()
	// Several cases can be ready at once: Close also drops the torrent, and a
	// cancellation racing with the metadata wins.
	switch {
	case ctx.Err() != nil:
		err = ctx.Err()
	case f.torrentDropCtx.Err() != nil:
		err = context.Canceled
	case f.heldTorrent != t:
		// A newer acquisition by this fetcher replaced the reference.
		err = context.Canceled
	default:
		select {
		case <-t.GotInfo():
		default:
			err = errors.New("torrent closed while resolving metadata")
		}
	}
	if f.heldTorrent != t {
		// Close or the newer acquisition already released this reference.
		return err
	}
	// The engine indexes torrents by a 20-byte wire hash. It can return an
	// already registered torrent whose full v2 hash differs from this request.
	if err == nil && f.expectedV2Hash != nil && sha256.Sum256(t.Metainfo().InfoBytes) != *f.expectedV2Hash {
		err = errMismatchedV2InfoHash
	}
	if err != nil {
		_ = f.releaseTorrent()
		return err
	}
	f.rememberMagnet(t)
	if f.pendingTrackers != nil {
		if info := t.Info(); info != nil && (info.Private == nil || !*info.Private) {
			t.AddTrackers(f.pendingTrackers)
		}
		f.pendingTrackers = nil
		f.publicTrackers = nil
	}
	if ready != nil {
		ready()
	}
	f.torrentReady.Store(true)
	if f.waitReady != nil {
		close(f.waitReady)
		f.waitReady = nil
	}
	return nil
}

func (f *Fetcher) seedRadio() float64 {
	var bytesRead int64
	if f.Meta().Res != nil {
		bytesRead = f.Meta().Res.Size
	} else {
		bytesRead = 0
	}
	if bytesRead <= 0 {
		return 0
	}

	f.seedMu.Lock()
	seedBytes := f.data.SeedBytes
	f.seedMu.Unlock()
	return float64(seedBytes) / float64(bytesRead)
}

type fetcherData struct {
	ResumeMetadata []byte `json:"resumeMetadata,omitempty"`
	Supplement     []byte `json:"supplement,omitempty"`
	Progress       fetcher.Progress
	SeedBytes      int64
	// SeedTime is the time in seconds to seed after downloading is complete.
	SeedTime int64
}

func closeClient() error {
	lock.Lock()
	defer lock.Unlock()
	return closeClientLocked()
}

func closeClientLocked() error {
	var err error
	for _, client := range clients {
		err = errors.Join(err, closeProxyClientLocked(client))
	}
	clear(torrentRefs)
	return err
}

func closeEmptyClientLocked(client *proxyClient) error {
	if len(client.Torrents()) != 0 {
		return nil
	}
	return closeProxyClientLocked(client)
}

func closeProxyClientLocked(client *proxyClient) error {
	delete(clients, client.policy)
	client.cancel()
	dhtBootstrap.remember(client.Client, time.Now())
	return errors.Join(client.Close()...)
}

type FetcherManager struct{ hints *routingHints }

func (fm *FetcherManager) Name() string {
	return "bt"
}

func (fm *FetcherManager) Filters() []*fetcher.SchemeFilter {
	return []*fetcher.SchemeFilter{
		{
			Type:    fetcher.FilterTypeUrl,
			Pattern: "MAGNET",
		},
		{
			Type:    fetcher.FilterTypeFile,
			Pattern: "TORRENT",
		},
		{
			Type:    fetcher.FilterTypeBase64,
			Pattern: "APPLICATION/X-BITTORRENT",
		},
	}
}

func (fm *FetcherManager) Build() fetcher.Fetcher {
	return &Fetcher{hints: fm.hints}
}

func (fm *FetcherManager) ParseName(u string) string {
	var name string
	url, err := url.Parse(u)
	if err != nil {
		return ""
	}

	params := url.Query()
	if params.Get("dn") != "" {
		return params.Get("dn")
	}
	if params.Get("xt") != "" {
		xt := strings.Split(params.Get("xt"), ":")
		return xt[len(xt)-1]
	}
	return name
}

func (fm *FetcherManager) AutoRename() bool {
	return false
}

func (fm *FetcherManager) DefaultConfig() any {
	return &config{
		ListenPort: 0,
		Trackers:   []string{},
		SeedKeep:   false,
		SeedRatio:  1.0,
		SeedTime:   120 * 60,
	}
}

func (fm *FetcherManager) Store(f fetcher.Fetcher) (data any, err error) {
	_f := f.(*Fetcher)
	if _f.pathStorage != nil {
		_f.opMu.Lock()
		defer _f.opMu.Unlock()
	}
	// Persist a snapshot: doUpload keeps updating the seeding counters while
	// the storage serializes.
	_f.seedMu.Lock()
	defer _f.seedMu.Unlock()
	return &fetcherData{
		ResumeMetadata: _f.data.ResumeMetadata,
		Supplement:     _f.data.Supplement, // immutable, replaced only under seedMu
		Progress:       slices.Clone(_f.data.Progress),
		SeedBytes:      _f.data.SeedBytes,
		SeedTime:       _f.data.SeedTime,
	}, nil
}

func (fm *FetcherManager) Restore() (v any, f func(meta *fetcher.FetcherMeta, v any) fetcher.Fetcher) {
	return &fetcherData{}, func(meta *fetcher.FetcherMeta, v any) fetcher.Fetcher {
		return &Fetcher{
			hints: fm.hints,
			meta:  meta,
			data:  v.(*fetcherData),
		}
	}
}

func (fm *FetcherManager) Close() error {
	err := closeClient()
	fm.hints.save()
	return err
}

// BEP 20 reserves four bytes for the version, excluding the build suffix.
func bep20Version(version string) string {
	numeric, _, _ := strings.Cut(version, "-")
	digits := strings.Map(func(r rune) rune {
		if r >= '0' && r <= '9' {
			return r
		}
		return -1
	}, numeric)
	return (digits + "0000")[:4]
}
