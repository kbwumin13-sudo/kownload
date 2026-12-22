package download

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	gohttp "net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	httpFetcher "github.com/GopeedLab/gopeed/internal/protocol/http"
	"github.com/GopeedLab/gopeed/internal/test"
	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/GopeedLab/gopeed/pkg/protocol/http"
	"github.com/GopeedLab/gopeed/pkg/util"
	"github.com/armon/go-socks5"
)

var testDownloadOpt = &base.Options{
	Path: test.Dir,
	Name: test.DownloadName,
	Extra: http.OptsExtra{
		Connections: 4,
	},
}

func TestDownloader_Resolve(t *testing.T) {
	listener := test.StartTestFileServer()
	defer listener.Close()

	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()
	req := &base.Request{
		URL: "http://" + listener.Addr().String() + "/" + test.BuildName,
	}
	rr, err := downloader.Resolve(req, nil)
	if err != nil {
		t.Fatal(err)
	}
	want := &base.Resource{
		Size:  test.BuildSize,
		Range: true,
		Files: []*base.FileInfo{
			{
				Name: test.BuildName,
				Path: "",
				Size: test.BuildSize,
			},
		},
	}
	if !test.AssertResourceEqual(want, rr.Res) {
		t.Errorf("Resolve() got = %v, want %v", rr.Res, want)
	}
}

func TestDownloader_Create(t *testing.T) {
	listener := test.StartTestFileServer()
	defer listener.Close()

	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()
	req := &base.Request{
		URL: "http://" + listener.Addr().String() + "/" + test.BuildName,
	}
	rr, err := downloader.Resolve(req, testDownloadOpt)
	if err != nil {
		t.Fatal(err)
	}

	var wg sync.WaitGroup
	wg.Add(1)
	downloader.Listener(func(event *Event) {
		if event.Key == EventKeyDone {
			wg.Done()
		}
	})
	_, err = downloader.Create(rr.ID)
	if err != nil {
		t.Fatal(err)
	}
	wg.Wait()
	want := test.FileMd5(test.BuildFile)
	got := test.FileMd5(test.DownloadFile)
	if want != got {
		t.Errorf("Downloader_Create() got = %v, want %v", got, want)
	}
}

func TestDownloader_CreateNotInWhite(t *testing.T) {
	listener := test.StartTestFileServer()
	defer listener.Close()

	downloader := NewDownloader(&DownloaderConfig{
		WhiteDownloadDirs: []string{"./downloads"},
	})
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()
	req := &base.Request{
		URL: "http://" + listener.Addr().String() + "/" + test.BuildName,
	}
	// With new fetcher design, white list check happens during Resolve (not Create)
	// because Resolve now requires Options which includes the download path
	_, err := downloader.Resolve(req, testDownloadOpt)
	if err == nil {
		t.Error("TestDownloader_CreateNotInWhite() expected error but got nil")
	}
	if !strings.Contains(err.Error(), "white") {
		t.Errorf("TestDownloader_CreateNotInWhite() got = %v, want error containing 'white'", err.Error())
	}
}

// Batch identity and filter tests need independently completed files,
// without writing ten 200 MiB duplicates into a shared worktree.
func batchHTTPFixture(t *testing.T) (string, *base.Options) {
	t.Helper()
	payload := bytes.Repeat([]byte("batch-v1"), 256*1024)
	origin := httptest.NewServer(gohttp.HandlerFunc(func(w gohttp.ResponseWriter, r *gohttp.Request) {
		gohttp.ServeContent(w, r, test.BuildName, time.Unix(1, 0), bytes.NewReader(payload))
	}))
	t.Cleanup(origin.Close)
	return origin.URL + "/" + test.BuildName, &base.Options{Path: t.TempDir(), Name: test.DownloadName, Extra: http.OptsExtra{Connections: 4}}
}

func expectBatchDone(t *testing.T, d *Downloader, count int) func() {
	t.Helper()
	type result struct {
		id  string
		err error
	}
	events := make(chan result, 2*count)
	d.Listener(func(e *Event) {
		if e.Key == EventKeyDone || e.Key == EventKeyError {
			var err error
			if e.Key == EventKeyError {
				err = fmt.Errorf("download failed: %v", e.Err)
			}
			select {
			case events <- result{e.Task.ID, err}:
			default:
			}
		}
	})
	return func() {
		t.Helper()
		deadline := time.NewTimer(45 * time.Second)
		defer deadline.Stop()
		finished := make(map[string]bool)
		for len(finished) < count {
			select {
			case event := <-events:
				if event.err != nil {
					t.Fatal(event.err)
				}
				if finished[event.id] {
					t.Fatalf("duplicate completion for %s", event.id)
				}
				finished[event.id] = true
			case <-deadline.C:
				t.Fatalf("only %d/%d downloads complete", len(finished), count)
			}
		}
	}
}

func TestDownloader_CreateDirectBatch(t *testing.T) {
	url, opts := batchHTTPFixture(t)

	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		downloader.Delete(nil, true)
		downloader.Clear()
	}()

	reqs := make([]*base.CreateTaskBatchItem, 0)
	fileNames := make([]string, 0)
	for i := 0; i < 5; i++ {
		req := &base.Request{
			URL: url,
		}
		reqs = append(reqs, &base.CreateTaskBatchItem{
			Req: req,
		})
		if i == 0 {
			fileNames = append(fileNames, test.DownloadName)
		} else {
			arr := strings.Split(test.DownloadName, ".")
			fileNames = append(fileNames, arr[0]+" ("+strconv.Itoa(i)+")."+arr[1])
		}
	}

	wait := expectBatchDone(t, downloader, len(reqs))
	_, err := downloader.CreateDirectBatch(&base.CreateTaskBatch{
		Reqs: reqs,
		Opts: opts,
	})
	if err != nil {
		t.Fatal(err)
	}

	wait()

	tasks := downloader.GetTasks()
	if len(tasks) != len(reqs) {
		t.Errorf("CreateDirectBatch() task got = %v, want %v", len(tasks), len(reqs))
	}

	// Collect all task names
	taskNames := make(map[string]bool)
	for _, task := range tasks {
		taskNames[task.Meta.Opts.Name] = true
	}

	// Check that we have the expected number of unique task names
	if len(taskNames) != len(reqs) {
		t.Errorf("CreateDirectBatch() unique task names got = %v, want %v, names: %v", len(taskNames), len(reqs), taskNames)
	}

	// Check that all task files exist
	for name := range taskNames {
		if _, err := os.Stat(filepath.Join(opts.Path, name)); os.IsNotExist(err) {
			t.Errorf("CreateDirectBatch() file not exist: %v", name)
		}
	}

}

func TestDownloader_CreateWithProxy(t *testing.T) {
	const filename, content = "proxy-fixture.txt", "range-capable fixture served over TLS"
	origin := httptest.NewTLSServer(gohttp.HandlerFunc(func(w gohttp.ResponseWriter, r *gohttp.Request) {
		gohttp.ServeContent(w, r, filename, time.Time{}, strings.NewReader(content))
	}))
	defer origin.Close()
	originAddress := origin.Listener.Addr().String()
	_, originPort, err := net.SplitHostPort(originAddress)
	if err != nil {
		t.Fatal(err)
	}

	plain, plainDials := startResolveSOCKSProxy(t, originAddress, "", "", false)
	auth, authDials := startResolveSOCKSProxy(t, originAddress, "admin", "123", false)
	rejecting, rejectingDials := startResolveSOCKSProxy(t, originAddress, "", "", true)
	system := &base.DownloaderProxyConfig{Enable: true, System: true}
	const childEnv = "GOPEED_TEST_CREATE_WITH_PROXY_CHILD"

	for _, tc := range []struct {
		name       string
		global     *base.DownloaderProxyConfig
		reqMode    base.RequestProxyMode
		envProxy   string
		proxyDials *atomic.Int64
		wantError  bool
	}{
		{name: "no_global_proxy"},
		{name: "disabled_global_proxy", global: &base.DownloaderProxyConfig{Scheme: "socks5", Host: plain}},
		{name: "system_without_proxy_environment", global: system},
		{name: "system_proxy_error", global: system, envProxy: rejecting, proxyDials: rejectingDials, wantError: true},
		{name: "system_with_proxy_environment", global: system, envProxy: plain, proxyDials: plainDials},
		{name: "missing_proxy_scheme", global: &base.DownloaderProxyConfig{Enable: true, Host: plain}},
		{name: "missing_proxy_host", global: &base.DownloaderProxyConfig{Enable: true, Scheme: "socks5"}},
		{name: "global_proxy", global: &base.DownloaderProxyConfig{Enable: true, Scheme: "socks5", Host: plain}, proxyDials: plainDials},
		{name: "authenticated_global_proxy", global: &base.DownloaderProxyConfig{Enable: true, Scheme: "socks5", Host: auth, Usr: "admin", Pwd: "123"}, proxyDials: authDials},
		{name: "request_follows_global", global: &base.DownloaderProxyConfig{Enable: true, Scheme: "socks5", Host: plain}, reqMode: base.RequestProxyModeFollow, proxyDials: plainDials},
		{name: "request_disables_global", global: &base.DownloaderProxyConfig{Enable: true, Scheme: "socks5", Host: plain}, reqMode: base.RequestProxyModeNone},
		{name: "request_custom_proxy", reqMode: base.RequestProxyModeCustom, proxyDials: plainDials},
	} {
		t.Run(tc.name, func(t *testing.T) {
			// net/http caches its environment proxy settings for the lifetime of
			// the process. Give each system proxy case a fresh test process.
			if tc.global == system && os.Getenv(childEnv) != tc.name {
				ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
				defer cancel()
				cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestDownloader_CreateWithProxy$/^"+tc.name+"$", "-test.timeout=15s")
				cmd.Env = append(os.Environ(), childEnv+"="+tc.name)
				if output, err := cmd.CombinedOutput(); err != nil {
					t.Fatalf("isolated system proxy test: %v\n%s", err, output)
				}
				return
			}
			if tc.global == system {
				for _, key := range []string{"HTTP_PROXY", "http_proxy", "HTTPS_PROXY", "https_proxy", "NO_PROXY", "no_proxy", "REQUEST_METHOD"} {
					t.Setenv(key, "")
				}
			}

			address := originAddress
			if tc.envProxy != "" {
				t.Setenv("HTTP_PROXY", "socks5://"+tc.envProxy)
				t.Setenv("HTTPS_PROXY", "socks5://"+tc.envProxy)
				// The environment policy automatically bypasses IP loopback.
				// Only the local SOCKS5 fixture resolves this hostname.
				address = net.JoinHostPort(resolveSOCKSFixtureHost, originPort)
			}

			downloader := NewDownloader(&DownloaderConfig{FetchManagers: []fetcher.FetcherManager{new(httpFetcher.FetcherManager)}})
			if err := downloader.Setup(); err != nil {
				t.Fatal(err)
			}
			defer downloader.Clear()
			downloader.cfg.DownloaderStoreConfig.Proxy = tc.global

			req := &base.Request{URL: "https://" + address + "/" + filename, SkipVerifyCert: true}
			if tc.reqMode != "" {
				req.Proxy = &base.RequestProxy{Mode: tc.reqMode, Scheme: "socks5", Host: plain}
			}

			before := plainDials.Load() + authDials.Load() + rejectingDials.Load()
			var expectedBefore int64
			if tc.proxyDials != nil {
				expectedBefore = tc.proxyDials.Load()
			}
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			rr, err := downloader.ResolveContext(ctx, req, nil)
			if tc.proxyDials != nil {
				if tc.proxyDials.Load() == expectedBefore {
					t.Errorf("resolve did not use the configured SOCKS5 proxy")
				}
			} else if plainDials.Load()+authDials.Load()+rejectingDials.Load() != before {
				t.Errorf("direct resolve used SOCKS5")
			}
			if tc.wantError {
				if err == nil {
					t.Fatal("resolve succeeded after proxy rejected the connection")
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			want := &base.Resource{
				Size:  int64(len(content)),
				Range: true,
				Files: []*base.FileInfo{{Name: filename, Path: "", Size: int64(len(content))}},
			}
			if !test.AssertResourceEqual(want, rr.Res) {
				t.Errorf("Resolve() got = %v, want %v", rr.Res, want)
			}
		})
	}
}

const resolveSOCKSFixtureHost = "proxy-fixture.invalid"

type resolveSOCKSFixtureResolver struct{}

func (resolveSOCKSFixtureResolver) Resolve(ctx context.Context, name string) (context.Context, net.IP, error) {
	if name != resolveSOCKSFixtureHost {
		return ctx, nil, fmt.Errorf("unexpected SOCKS5 hostname %q", name)
	}
	return ctx, net.IPv4(127, 0, 0, 1), nil
}

func startResolveSOCKSProxy(t *testing.T, origin, user, password string, reject bool) (string, *atomic.Int64) {
	t.Helper()
	dials := new(atomic.Int64)
	cfg := &socks5.Config{
		Resolver: resolveSOCKSFixtureResolver{},
		Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
			if address != origin {
				return nil, fmt.Errorf("unexpected SOCKS5 destination %q", address)
			}
			dials.Add(1)
			if reject {
				return nil, errors.New("test proxy rejected connection")
			}
			return (&net.Dialer{Timeout: time.Second}).DialContext(ctx, network, address)
		},
	}
	if user != "" {
		cfg.Credentials = socks5.StaticCredentials{user: password}
	}
	proxy, err := socks5.New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	go proxy.Serve(listener)
	return listener.Addr().String(), dials
}

func TestDownloader_CreateRename(t *testing.T) {
	listener := test.StartTestFileServer()
	defer listener.Close()

	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	req := &base.Request{
		URL: "http://" + listener.Addr().String() + "/" + test.BuildName,
	}
	var wg sync.WaitGroup
	wg.Add(2)
	downloader.Listener(func(event *Event) {
		if event.Key == EventKeyDone {
			wg.Done()
		}
	})
	for i := 0; i < 2; i++ {
		_, err := downloader.CreateDirect(req, &base.Options{
			Path: test.Dir,
			Name: test.DownloadName,
			Extra: http.OptsExtra{
				Connections: 4,
			},
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	wg.Wait()

	want := test.FileMd5(test.BuildFile)
	got := test.FileMd5(test.DownloadFile)
	if want != got {
		t.Errorf("Downloader_CreateRename() got = %v, want %v", got, want)
	}
	got = test.FileMd5(test.DownloadRenameFile)
	if want != got {
		t.Errorf("Downloader_CreateRename() got = %v, want %v", got, want)
	}
}

// pauseResumeBodyWriter uses the existing REST pause fixture's body gate:
// metadata probes complete normally, while actual bodies remain unfinished.
// Request cancellation releases the handler during a real Pause/Close.
type pauseResumeBodyWriter struct {
	gohttp.ResponseWriter
	request *gohttp.Request
	gate    <-chan struct{}
	entered func()
}

func (w *pauseResumeBodyWriter) Write(p []byte) (int, error) {
	if len(p) <= 1 {
		return w.ResponseWriter.Write(p)
	}
	n, err := w.ResponseWriter.Write(p[:1])
	if err != nil {
		return n, err
	}
	if f, ok := w.ResponseWriter.(gohttp.Flusher); ok {
		f.Flush()
	}
	w.entered()
	select {
	case <-w.gate:
		more, err := w.ResponseWriter.Write(p[n:])
		return n + more, err
	case <-w.request.Context().Done():
		return n, w.request.Context().Err()
	}
}

func TestDownloader_StoreAndRestore(t *testing.T) {
	testSinglePauseResume(t, true)
}

// Synchronize on a real in-flight response and the completed pause, not a
// sleep. Both the in-place and reopened downloader must return the same bytes.
func testSinglePauseResume(t *testing.T, reopen bool) {
	payload := bytes.Repeat([]byte("store-and-resume!"), 32768)
	gate, bodyEntered := make(chan struct{}), make(chan struct{})
	var releaseOnce, enteredOnce sync.Once
	release := func() { releaseOnce.Do(func() { close(gate) }) }
	source := httptest.NewServer(gohttp.HandlerFunc(func(w gohttp.ResponseWriter, r *gohttp.Request) {
		w.Header().Set("ETag", `"store-and-resume-v1"`)
		writer := &pauseResumeBodyWriter{ResponseWriter: w, request: r, gate: gate,
			entered: func() { enteredOnce.Do(func() { close(bodyEntered) }) }}
		gohttp.ServeContent(writer, r, "stored.bin", time.Unix(1, 0), bytes.NewReader(payload))
	}))
	defer source.Close()
	defer release()
	storageDir, outputDir := t.TempDir(), t.TempDir()
	var cfg *DownloaderConfig
	if reopen {
		cfg = &DownloaderConfig{Storage: NewBoltStorage(storageDir)}
	}
	downloader := NewDownloader(cfg)
	defer func() { _ = downloader.Clear() }()
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	type fixtureEvent struct {
		key EventKey
		id  string
		err error
	}
	events := make(chan fixtureEvent, 16)
	overflow := make(chan struct{}, 1)
	listen := func(d *Downloader) {
		d.Listener(func(event *Event) {
			switch event.Key {
			case EventKeyStart, EventKeyPause, EventKeyDone, EventKeyError:
				select {
				case events <- fixtureEvent{key: event.Key, id: event.Task.ID, err: event.Err}:
				default:
					select {
					case overflow <- struct{}{}:
					default:
					}
				}
			}
		})
	}
	listen(downloader)
	rr, err := downloader.Resolve(&base.Request{URL: source.URL + "/stored.bin"}, &base.Options{Path: outputDir, Name: "stored.bin", Extra: http.OptsExtra{Connections: 4}})
	if err != nil {
		t.Fatal(err)
	}
	id, err := downloader.Create(rr.ID)
	if err != nil {
		t.Fatal(err)
	}
	waitEvent := func(key EventKey) {
		t.Helper()
		deadline := time.NewTimer(45 * time.Second)
		defer deadline.Stop()
		for {
			var event fixtureEvent
			select {
			case <-deadline.C:
				t.Fatalf("timed out waiting for %v, task status %v", key, downloader.GetTask(id).Status)
			case event = <-events:
			case <-overflow:
				t.Fatal("fixture event diagnostics overflowed")
			}
			if event.id != id || event.err != nil || event.key == EventKeyError {
				t.Fatalf("fixture event=%s task=%s error=%v", event.key, event.id, event.err)
			}
			if event.key == key {
				return
			}
			if event.key == EventKeyDone {
				t.Fatal("body gate allowed premature completion")
			}
		}
	}
	waitEvent(EventKeyStart)
	select {
	case <-bodyEntered:
	case <-time.After(30 * time.Second):
		t.Fatal("no response body")
	}
	if err := downloader.Pause(&TaskFilter{IDs: []string{id}}); err != nil {
		t.Fatal(err)
	}
	waitEvent(EventKeyPause) // native pause and Store have finished before closing Bolt
	if task := downloader.GetTask(id); task == nil || task.Status != base.DownloadStatusPause {
		t.Fatal("task did not enter persisted Pause")
	}
	if reopen {
		if err := downloader.Close(); err != nil {
			t.Fatal(err)
		}
		downloader = NewDownloader(&DownloaderConfig{Storage: NewBoltStorage(storageDir)})
		if err := downloader.Setup(); err != nil {
			t.Fatal(err)
		}
		task := downloader.GetTask(id)
		if task == nil || task.Status != base.DownloadStatusPause || task.Meta.SingleFilepath() != filepath.Join(outputDir, "stored.bin") {
			t.Fatal("stored task identity/status/path did not survive Bolt reopen")
		}
		listen(downloader)
	}
	if err := downloader.Continue(&TaskFilter{IDs: []string{id}}); err != nil {
		t.Fatal(err)
	}
	release()
	waitEvent(EventKeyDone)
	task := downloader.GetTask(id)
	if task == nil || task.Status != base.DownloadStatusDone {
		t.Fatal("restored task did not complete")
	}
	got, err := os.ReadFile(task.Meta.SingleFilepath())
	if err != nil || !bytes.Equal(got, payload) {
		t.Fatalf("StoreAndRestore output differs: bytes=%d want=%d error=%v", len(got), len(payload), err)
	}
}

func TestDownloader_Protocol_Config(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	var httpCfg map[string]any
	exits := downloader.getProtocolConfig("http", &httpCfg)
	if !exits {
		t.Errorf("getProtocolConfig() got = %v, want %v", exits, true)
	}

	storeCfg := &base.DownloaderStoreConfig{
		DownloadDir: "./downloads",
		ProtocolConfig: map[string]any{
			"http": map[string]any{
				"connections": 4,
			},
			"bt": map[string]any{
				"trackerSubscribeUrls": []string{
					"https://raw.githubusercontent.com/XIU2/TrackersListCollection/master/best.txt",
				},
				"trackers": []string{
					"udp://tracker.coppersurfer.tk:6969/announce",
					"udp://tracker.leechers-paradise.org:6969/announce",
				},
			},
		},
		Extra: map[string]any{
			"theme": "dark",
		},
	}

	if err := downloader.PutConfig(storeCfg); err != nil {
		t.Fatal(err)
	}

	newStoreCfg, err := downloader.GetConfig()
	if err != nil {
		t.Fatal(err)
	}

	if !test.JsonEqual(storeCfg, newStoreCfg) {
		t.Errorf("GetConfig() got = %v, want %v", test.ToJson(storeCfg), test.ToJson(newStoreCfg))
	}
}

func TestDownloader_GetTasksByFilter(t *testing.T) {
	url, opts := batchHTTPFixture(t)

	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		downloader.Delete(nil, true)
		downloader.Clear()
	}()

	reqs := make([]*base.CreateTaskBatchItem, 0)
	fileNames := make([]string, 0)
	for i := 0; i < 10; i++ {
		req := &base.Request{
			URL: url,
		}
		reqs = append(reqs, &base.CreateTaskBatchItem{
			Req: req,
		})
		if i == 0 {
			fileNames = append(fileNames, test.DownloadName)
		} else {
			arr := strings.Split(test.DownloadName, ".")
			fileNames = append(fileNames, arr[0]+" ("+strconv.Itoa(i)+")."+arr[1])
		}
	}

	wait := expectBatchDone(t, downloader, len(reqs))
	taskIds, err := downloader.CreateDirectBatch(&base.CreateTaskBatch{
		Reqs: reqs,
		Opts: &base.Options{
			Path: opts.Path,
			Name: test.DownloadName,
			Extra: http.OptsExtra{
				Connections: 4,
			},
		},
	})
	if err != nil {
		t.Fatal(err)
	}

	wait()

	t.Run("GetTasksByFilter nil", func(t *testing.T) {
		tasks := downloader.GetTasksByFilter(nil)
		if len(tasks) != len(reqs) {
			t.Errorf("GetTasksByFilter nil task got = %v, want %v", len(tasks), len(reqs))
		}
	})

	t.Run("GetTasksByFilter empty", func(t *testing.T) {
		tasks := downloader.GetTasksByFilter(&TaskFilter{})
		if len(tasks) != len(reqs) {
			t.Errorf("GetTasksByFilter empty task got = %v, want %v", len(tasks), len(reqs))
		}
	})

	t.Run("GetTasksByFilter ids", func(t *testing.T) {
		tasks := downloader.GetTasksByFilter(&TaskFilter{
			IDs: taskIds,
		})
		if len(tasks) != len(reqs) {
			t.Errorf("GetTasksByFilter ids task got = %v, want %v", len(tasks), len(reqs))
		}
	})

	t.Run("GetTasksByFilter match ids", func(t *testing.T) {
		tasks := downloader.GetTasksByFilter(&TaskFilter{
			IDs: []string{taskIds[0]},
		})
		if len(tasks) != 1 {
			t.Errorf("GetTasksByFilter ids task got = %v, want %v", len(tasks), 1)
		}
	})

	t.Run("GetTasksByFilter not match ids", func(t *testing.T) {
		tasks := downloader.GetTasksByFilter(&TaskFilter{
			IDs: []string{"xxx"},
		})
		if len(tasks) != 0 {
			t.Errorf("GetTasksByFilter ids task got = %v, want %v", len(tasks), 0)
		}
	})

	t.Run("GetTasksByFilter status", func(t *testing.T) {
		tasks := downloader.GetTasksByFilter(&TaskFilter{
			Statuses: []base.Status{base.DownloadStatusDone},
		})
		if len(tasks) != len(reqs) {
			t.Errorf("GetTasksByFilter status task got = %v, want %v", len(tasks), len(reqs))
		}
	})

	t.Run("GetTasksByFilter not match status", func(t *testing.T) {
		tasks := downloader.GetTasksByFilter(&TaskFilter{
			Statuses: []base.Status{base.DownloadStatusError},
		})
		if len(tasks) != 0 {
			t.Errorf("GetTasksByFilter status task got = %v, want %v", len(tasks), 0)
		}
	})

	t.Run("GetTasksByFilter match notStatus", func(t *testing.T) {
		tasks := downloader.GetTasksByFilter(&TaskFilter{
			NotStatuses: []base.Status{base.DownloadStatusRunning, base.DownloadStatusPause},
		})
		if len(tasks) != len(reqs) {
			t.Errorf("GetTasksByFilter match notStatus task got = %v, want %v", len(tasks), len(reqs))
		}
	})

	t.Run("GetTasksByFilter not match notStatus", func(t *testing.T) {
		tasks := downloader.GetTasksByFilter(&TaskFilter{
			NotStatuses: []base.Status{base.DownloadStatusDone},
		})
		if len(tasks) != 0 {
			t.Errorf("GetTasksByFilter not match notStatus task got = %v, want %v", len(tasks), 0)
		}
	})

	t.Run("GetTasksByFilter match ids and status", func(t *testing.T) {
		tasks := downloader.GetTasksByFilter(&TaskFilter{
			IDs:      []string{taskIds[0]},
			Statuses: []base.Status{base.DownloadStatusDone},
		})
		if len(tasks) != 1 {
			t.Errorf("GetTasksByFilter match ids and status task got = %v, want %v", len(tasks), 1)
		}
	})

	t.Run("GetTasksByFilter not match ids and status", func(t *testing.T) {
		tasks := downloader.GetTasksByFilter(&TaskFilter{
			IDs:      []string{taskIds[0]},
			Statuses: []base.Status{base.DownloadStatusError},
		})
		if len(tasks) != 0 {
			t.Errorf("GetTasksByFilter not match ids and status task got = %v, want %v", len(tasks), 0)
		}
	})

}

func TestDownloader_Stats(t *testing.T) {
	listener := test.StartTestFileServer()
	defer listener.Close()

	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// Test Stats for non-existent task
	_, err := downloader.Stats("non-existent-id")
	if err != ErrTaskNotFound {
		t.Errorf("Stats() expected ErrTaskNotFound, got %v", err)
	}

	// Create a task
	req := &base.Request{
		URL: "http://" + listener.Addr().String() + "/" + test.BuildName,
	}
	rr, err := downloader.Resolve(req, testDownloadOpt)
	if err != nil {
		t.Fatal(err)
	}

	var wg sync.WaitGroup
	wg.Add(1)
	downloader.Listener(func(event *Event) {
		if event.Key == EventKeyDone {
			wg.Done()
		}
	})

	taskId, err := downloader.Create(rr.ID)
	if err != nil {
		t.Fatal(err)
	}

	wg.Wait()

	// Test Stats for existing task
	stats, err := downloader.Stats(taskId)
	if err != nil {
		t.Errorf("Stats() unexpected error: %v", err)
	}
	if stats == nil {
		t.Error("Stats() returned nil stats")
	}
}

func TestDownloader_Delete(t *testing.T) {
	url, opts := batchHTTPFixture(t)

	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// Create multiple tasks
	taskCount := 3
	wait := expectBatchDone(t, downloader, taskCount)

	taskIds := make([]string, 0)
	for i := 0; i < taskCount; i++ {
		req := &base.Request{
			URL: url,
		}
		taskId, err := downloader.CreateDirect(req, opts)
		if err != nil {
			t.Fatal(err)
		}
		taskIds = append(taskIds, taskId)
	}

	wait()

	// Test Delete with filter (single task)
	t.Run("Delete single task by ID", func(t *testing.T) {
		initialCount := len(downloader.GetTasks())
		err := downloader.Delete(&TaskFilter{IDs: []string{taskIds[0]}}, true)
		if err != nil {
			t.Errorf("Delete() unexpected error: %v", err)
		}
		newCount := len(downloader.GetTasks())
		if newCount != initialCount-1 {
			t.Errorf("Delete() task count got = %v, want %v", newCount, initialCount-1)
		}
	})

	// Test Delete with non-matching filter (should do nothing)
	t.Run("Delete with non-matching filter", func(t *testing.T) {
		initialCount := len(downloader.GetTasks())
		err := downloader.Delete(&TaskFilter{IDs: []string{"non-existent-id"}}, true)
		if err != nil {
			t.Errorf("Delete() unexpected error: %v", err)
		}
		newCount := len(downloader.GetTasks())
		if newCount != initialCount {
			t.Errorf("Delete() task count got = %v, want %v", newCount, initialCount)
		}
	})

	// Test Delete by status
	t.Run("Delete by status", func(t *testing.T) {
		initialCount := len(downloader.GetTasks())
		err := downloader.Delete(&TaskFilter{Statuses: []base.Status{base.DownloadStatusDone}}, false)
		if err != nil {
			t.Errorf("Delete() unexpected error: %v", err)
		}
		newCount := len(downloader.GetTasks())
		if newCount != 0 {
			t.Errorf("Delete() should have deleted all done tasks, got %v remaining", newCount)
		}
		_ = initialCount // suppress unused variable warning
	})
}

func TestDownloader_PauseAndContinue(t *testing.T) {
	testSinglePauseResume(t, false)
}

func TestDownloader_PauseAllAndContinueAll(t *testing.T) {
	payload := bytes.Repeat([]byte("pause-all-resume!"), 32768)
	gate := make(chan struct{})
	var releaseOnce sync.Once
	release := func() { releaseOnce.Do(func() { close(gate) }) }
	bodyEntered := make(chan string, 32)
	var entered sync.Map
	source := httptest.NewServer(gohttp.HandlerFunc(func(w gohttp.ResponseWriter, r *gohttp.Request) {
		w.Header().Set("ETag", `"pause-all-resume-v1"`)
		writer := &pauseResumeBodyWriter{ResponseWriter: w, request: r, gate: gate, entered: func() {
			if _, loaded := entered.LoadOrStore(r.URL.Path, true); !loaded {
				bodyEntered <- r.URL.Path
			}
		}}
		gohttp.ServeContent(writer, r, filepath.Base(r.URL.Path), time.Unix(1, 0), bytes.NewReader(payload))
	}))
	defer source.Close()
	defer release()
	outputDir := t.TempDir()
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// The callback may run under lifecycle locks. Copy only the event snapshot;
	// never reenter the downloader, block, or call testing methods from it.
	type fixtureEvent struct {
		at         time.Duration
		key        EventKey
		id         string
		status     base.Status
		downloaded int64
		err        error
	}
	started := time.Now()
	events := make(chan fixtureEvent, 64)
	overflow := make(chan struct{}, 1)
	downloader.Listener(func(event *Event) {
		switch event.Key {
		case EventKeyStart, EventKeyPause, EventKeyDone, EventKeyError, EventKeyFinally:
		default:
			return
		}
		snapshot := fixtureEvent{at: time.Since(started), key: event.Key, id: event.Task.ID,
			status: event.Task.Status, downloaded: event.Task.Progress.Downloaded, err: event.Err}
		select {
		case events <- snapshot:
		default:
			select {
			case overflow <- struct{}{}:
			default:
			}
		}
	})

	taskCount := 3
	taskIds := make([]string, 0, taskCount)
	taskSet := make(map[string]bool, taskCount)
	done := make(map[string]bool, taskCount)
	startedTasks := make(map[string]bool, taskCount)
	pausedTasks := make(map[string]bool, taskCount)
	observe := func(stage string, event fixtureEvent) {
		if !taskSet[event.id] {
			t.Fatalf("fixture stage=%s unexpected task event id=%s", stage, event.id)
		}
		t.Logf("fixture stage=%s at=%s event=%s task=%s status=%s downloaded=%d",
			stage, event.at, event.key, event.id, event.status, event.downloaded)
		if event.key == EventKeyError || event.err != nil {
			// Report actual error classification without printing a request, URL,
			// arbitrary error text, headers, validator values, or fixture contents.
			var requestError *httpFetcher.RequestError
			statusCode := 0
			if errors.As(event.err, &requestError) {
				statusCode = requestError.Code
			}
			t.Fatalf("fixture task=%s stage=%s error_event=%s type=%T http_status=%d unsafe_resume=%t no_saved_overlap=%t canceled=%t deadline=%t unexpected_eof=%t",
				event.id, stage, event.key, event.err, statusCode,
				errors.Is(event.err, httpFetcher.ErrUnsafeResume),
				event.err != nil && strings.HasSuffix(event.err.Error(), ": no saved overlap available"),
				errors.Is(event.err, context.Canceled), errors.Is(event.err, context.DeadlineExceeded), errors.Is(event.err, io.ErrUnexpectedEOF))
		}
		if event.key == EventKeyStart {
			startedTasks[event.id] = true
		}
		if event.key == EventKeyPause {
			pausedTasks[event.id] = true
		}
		if event.key == EventKeyDone {
			if done[event.id] {
				t.Fatalf("fixture task=%s duplicate done event", event.id)
			}
			done[event.id] = true
		}
	}
	drain := func(stage string) {
		for {
			select {
			case event := <-events:
				observe(stage, event)
			case <-overflow:
				t.Fatalf("fixture stage=%s event diagnostics overflowed", stage)
			default:
				return
			}
		}
	}

	// Hold all three actual bodies until after PauseAll/ContinueAll; creation
	// latency and prefetch speed cannot turn an earlier task into Done.
	for i := 0; i < taskCount; i++ {
		req := &base.Request{URL: fmt.Sprintf("%s/file-%d.bin", source.URL, i)}
		opts := &base.Options{Path: outputDir, Name: fmt.Sprintf("file-%d.bin", i), Extra: http.OptsExtra{Connections: 4}}
		rr, err := downloader.Resolve(req, opts)
		if err != nil {
			t.Fatal(err)
		}
		taskId, err := downloader.Create(rr.ID)
		if err != nil {
			t.Fatal(err)
		}
		taskIds = append(taskIds, taskId)
		taskSet[taskId] = true
		t.Logf("fixture stage=created task=%s member=%d/%d", taskId, i+1, taskCount)
		drain("created")
	}

	for len(startedTasks) < taskCount {
		select {
		case event := <-events:
			observe("started", event)
		case <-overflow:
			t.Fatal("fixture event diagnostics overflowed")
		}
	}
	for i := 0; i < taskCount; i++ {
		<-bodyEntered
	}
	if len(done) != 0 {
		t.Fatal("body gate allowed premature completion")
	}
	t.Logf("fixture stage=pause-requested tasks=%v", taskIds)
	if err := downloader.Pause(nil); err != nil {
		t.Fatal(err)
	}
	for len(pausedTasks) < taskCount {
		select {
		case event := <-events:
			observe("pausing", event)
		case <-overflow:
			t.Fatal("fixture event diagnostics overflowed")
		}
	}
	drain("paused")

	pausedCount := 0
	for _, taskId := range taskIds {
		// Same lookup/clone path as GetTask. This fixture's only pauseDone assignment
		// is synchronous in the Pause call above; no further Pause/Close is issued
		// while this test goroutine reads it. Closing the channel is asynchronous.
		fixtureTask := downloader.getTask(taskId)
		task := fixtureTask.clone()
		pauseState := "unset"
		if fixtureTask.pauseDone != nil {
			select {
			case <-fixtureTask.pauseDone:
				pauseState = "closed"
			default:
				pauseState = "pending"
			}
		}
		t.Logf("fixture stage=paused task=%s status=%s downloaded=%d pause_done=%s checkpoint=skipped",
			taskId, task.Status, task.Progress.Downloaded, pauseState)
		if task.Status == base.DownloadStatusPause {
			pausedCount++
		}
	}
	if pausedCount != taskCount {
		t.Errorf("Expected %d paused tasks, got %d", taskCount, pausedCount)
	}

	// Continue all tasks with nil filter.
	t.Logf("fixture stage=continue-requested tasks=%v done_events=%d", taskIds, len(done))
	if err := downloader.Continue(nil); err != nil {
		t.Fatal(err)
	}
	for _, taskId := range taskIds {
		task := downloader.GetTask(taskId)
		t.Logf("fixture stage=continue-returned task=%s status=%s downloaded=%d", taskId, task.Status, task.Progress.Downloaded)
	}
	release()
	for len(done) < taskCount {
		select {
		case event := <-events:
			observe("waiting-for-done", event)
		case <-overflow:
			t.Fatal("fixture event diagnostics overflowed")
		}
	}
	drain("all-done")

	doneCount := 0
	for _, taskId := range taskIds {
		task := downloader.GetTask(taskId)
		if task.Status == base.DownloadStatusDone {
			doneCount++
		}
		path := task.Meta.SingleFilepath()
		info, err := os.Stat(path)
		if err != nil {
			t.Fatalf("fixture task=%s output stat: %T", taskId, err)
		}
		if info.Size() != int64(len(payload)) {
			t.Errorf("fixture task=%s size=%d want=%d", taskId, info.Size(), len(payload))
		}
		if got, err := os.ReadFile(path); err != nil || !bytes.Equal(got, payload) {
			t.Errorf("fixture task=%s output bytes differ from the full source payload: %v", taskId, err)
		}
	}
	if doneCount != taskCount {
		t.Errorf("Expected %d done tasks, got %d", taskCount, doneCount)
	}
	if err := downloader.Delete(nil, true); err != nil {
		t.Fatal(err)
	}
	drain("verified")
}

func TestDownloader_GetTask(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// Test GetTask for non-existent task
	task := downloader.GetTask("non-existent-id")
	if task != nil {
		t.Errorf("GetTask() expected nil for non-existent task, got %v", task)
	}
}

func TestDownloader_Emit(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// Test emit with no listener (should not panic)
	downloader.emit(EventKeyDone, nil)

	// Test emit with listener
	eventReceived := false
	downloader.Listener(func(event *Event) {
		eventReceived = true
	})
	downloader.emit(EventKeyDone, nil)
	if !eventReceived {
		t.Error("Event should have been received by listener")
	}
}

func TestDownloader_AutoExtract(t *testing.T) {
	// Create a temporary directory for extraction tests
	tempDir, err := os.MkdirTemp("", "downloader_extract_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create a test zip file
	zipPath := tempDir + "/test_archive.zip"
	if err := createTestArchive(zipPath); err != nil {
		t.Fatal(err)
	}

	// Verify isArchiveFile works correctly
	t.Run("isArchiveFile", func(t *testing.T) {
		if !isArchiveFile(zipPath) {
			t.Error("isArchiveFile should return true for .zip file")
		}
		if isArchiveFile(tempDir + "/test.txt") {
			t.Error("isArchiveFile should return false for .txt file")
		}
	})
}

// TestDownloader_AutoExtractWithProgress tests the auto-extract functionality with progress tracking
// This test exercises the ExtractStatus and ExtractProgress fields in the Progress struct
func TestDownloader_AutoExtractWithProgress(t *testing.T) {
	// Create a temporary directory for the test
	tempDir, err := os.MkdirTemp("", "auto_extract_progress_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create a test zip file to serve
	zipPath := tempDir + "/archive.zip"
	if err := createTestArchiveWithMultipleFiles(zipPath, 3); err != nil {
		t.Fatal(err)
	}

	// Start a simple HTTP server to serve the zip file
	server := startTestArchiveServer(zipPath)
	defer server.Close()

	// Create downloader
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// Track extraction status changes
	var extractStatusChanges []ExtractStatus
	var extractProgressValues []int
	var statusMutex sync.Mutex
	extractDoneCh := make(chan struct{})
	var extractDoneOnce sync.Once

	downloader.Listener(func(event *Event) {
		if event.Key == EventKeyProgress && event.Task != nil && event.Task.Progress != nil {
			statusMutex.Lock()
			status := event.Task.Progress.ExtractStatus
			progress := event.Task.Progress.ExtractProgress
			// Record status changes
			if status != ExtractStatusNone {
				if len(extractStatusChanges) == 0 || extractStatusChanges[len(extractStatusChanges)-1] != status {
					extractStatusChanges = append(extractStatusChanges, status)
				}
				extractProgressValues = append(extractProgressValues, progress)
			}
			statusMutex.Unlock()
			// Signal when extraction is done or errored
			if status == ExtractStatusDone || status == ExtractStatusError {
				extractDoneOnce.Do(func() {
					close(extractDoneCh)
				})
			}
		}
	})

	// Create request to download the zip file
	req := &base.Request{
		URL: "http://" + server.Addr().String() + "/archive.zip",
	}

	// Create task with AutoExtract enabled
	downloadDir := tempDir + "/downloads"
	taskId, err := downloader.CreateDirect(req, &base.Options{
		Path: downloadDir,
		Name: "archive.zip",
		Extra: http.OptsExtra{
			Connections: 1,
			AutoExtract: util.BoolPtr(true),
		},
	})
	if err != nil {
		t.Fatal(err)
	}

	// Wait for extraction to complete (with timeout)
	select {
	case <-extractDoneCh:
		// Extraction completed
	case <-time.After(30 * time.Second):
		t.Log("Extraction timed out, checking results anyway")
	}

	// Give a small buffer for final events to be processed
	time.Sleep(100 * time.Millisecond)

	// Verify task exists
	task := downloader.GetTask(taskId)
	if task == nil {
		t.Fatal("Task should exist")
	}

	// Verify extraction status changes occurred
	statusMutex.Lock()
	defer statusMutex.Unlock()

	t.Logf("Recorded extract status changes: %v", extractStatusChanges)
	t.Logf("Recorded extract progress values: %v", extractProgressValues)

	// Verify that we went through ExtractStatusExtracting
	foundExtracting := false
	for _, status := range extractStatusChanges {
		if status == ExtractStatusExtracting {
			foundExtracting = true
			break
		}
	}
	if !foundExtracting {
		t.Error("Expected ExtractStatusExtracting in status changes")
	}

	// Verify that we reached ExtractStatusDone
	foundDone := false
	for _, status := range extractStatusChanges {
		if status == ExtractStatusDone {
			foundDone = true
			break
		}
	}
	if !foundDone {
		t.Error("Expected ExtractStatusDone in status changes")
	}

	// Verify progress values include 100 (final)
	found100 := false
	for _, p := range extractProgressValues {
		if p == 100 {
			found100 = true
			break
		}
	}
	if !found100 {
		t.Error("Expected progress to reach 100")
	}

	// Verify extracted files exist
	extractedFile := downloadDir + "/test_0.txt"
	if _, err := os.Stat(extractedFile); os.IsNotExist(err) {
		t.Error("Expected extracted file to exist")
	}
}

// TestDownloader_AutoExtractWithDeleteAfterExtract tests the auto-extract with DeleteAfterExtract option
func TestDownloader_AutoExtractWithDeleteAfterExtract(t *testing.T) {
	// Create a temporary directory for the test
	tempDir, err := os.MkdirTemp("", "auto_extract_delete_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create a test zip file to serve
	zipPath := tempDir + "/archive.zip"
	if err := createTestArchiveWithMultipleFiles(zipPath, 2); err != nil {
		t.Fatal(err)
	}

	// Start a simple HTTP server to serve the zip file
	server := startTestArchiveServer(zipPath)
	defer server.Close()

	// Create downloader
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// Track extraction status changes
	extractDoneCh := make(chan struct{})
	var extractDoneOnce sync.Once

	downloader.Listener(func(event *Event) {
		if event.Key == EventKeyProgress && event.Task != nil && event.Task.Progress != nil {
			status := event.Task.Progress.ExtractStatus
			if status == ExtractStatusDone || status == ExtractStatusError {
				extractDoneOnce.Do(func() {
					close(extractDoneCh)
				})
			}
		}
	})

	// Create request to download the zip file
	req := &base.Request{
		URL: "http://" + server.Addr().String() + "/archive.zip",
	}

	// Create task with AutoExtract and DeleteAfterExtract enabled
	downloadDir := tempDir + "/downloads"
	_, err = downloader.CreateDirect(req, &base.Options{
		Path: downloadDir,
		Name: "archive.zip",
		Extra: http.OptsExtra{
			Connections:        1,
			AutoExtract:        util.BoolPtr(true),
			DeleteAfterExtract: true,
		},
	})
	if err != nil {
		t.Fatal(err)
	}

	// Wait for extraction to complete (with timeout)
	select {
	case <-extractDoneCh:
		// Extraction completed
	case <-time.After(10 * time.Second):
		t.Log("Extraction timed out")
	}

	// Give time for file deletion
	time.Sleep(200 * time.Millisecond)

	// Verify archive was deleted
	archivePath := downloadDir + "/archive.zip"
	if _, err := os.Stat(archivePath); !os.IsNotExist(err) {
		t.Error("Expected archive to be deleted after extraction")
	}

	// Verify extracted files exist
	extractedFile := downloadDir + "/test_0.txt"
	if _, err := os.Stat(extractedFile); os.IsNotExist(err) {
		t.Error("Expected extracted file to exist")
	}
}

// TestDownloader_AutoExtractError tests the auto-extract error handling path
func TestDownloader_AutoExtractError(t *testing.T) {
	// Create a temporary directory for the test
	tempDir, err := os.MkdirTemp("", "auto_extract_error_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create a corrupt zip file (just invalid data with .zip extension)
	corruptZipPath := tempDir + "/corrupt.zip"
	if err := os.WriteFile(corruptZipPath, []byte("this is not a valid zip file"), 0644); err != nil {
		t.Fatal(err)
	}

	// Start a simple HTTP server to serve the corrupt zip file
	server := startTestArchiveServer(corruptZipPath)
	defer server.Close()

	// Create downloader
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// Track extraction status changes
	var extractStatusChanges []ExtractStatus
	var statusMutex sync.Mutex
	extractDoneCh := make(chan struct{})
	var extractDoneOnce sync.Once

	downloader.Listener(func(event *Event) {
		if event.Key == EventKeyProgress && event.Task != nil && event.Task.Progress != nil {
			statusMutex.Lock()
			status := event.Task.Progress.ExtractStatus
			if status != ExtractStatusNone {
				if len(extractStatusChanges) == 0 || extractStatusChanges[len(extractStatusChanges)-1] != status {
					extractStatusChanges = append(extractStatusChanges, status)
				}
			}
			statusMutex.Unlock()
			if status == ExtractStatusDone || status == ExtractStatusError {
				extractDoneOnce.Do(func() {
					close(extractDoneCh)
				})
			}
		}
	})

	// Create request to download the corrupt zip file
	req := &base.Request{
		URL: "http://" + server.Addr().String() + "/corrupt.zip",
	}

	// Create task with AutoExtract enabled
	downloadDir := tempDir + "/downloads"
	_, err = downloader.CreateDirect(req, &base.Options{
		Path: downloadDir,
		Name: "corrupt.zip",
		Extra: http.OptsExtra{
			Connections: 1,
			AutoExtract: util.BoolPtr(true),
		},
	})
	if err != nil {
		t.Fatal(err)
	}

	// Wait for extraction to complete (with timeout)
	select {
	case <-extractDoneCh:
		// Extraction completed (should be error)
	case <-time.After(10 * time.Second):
		t.Log("Extraction timed out")
	}

	// Give a small buffer for final events to be processed
	time.Sleep(100 * time.Millisecond)

	// Verify extraction status changes include error
	statusMutex.Lock()
	defer statusMutex.Unlock()

	t.Logf("Recorded extract status changes: %v", extractStatusChanges)

	// Verify that we went through ExtractStatusExtracting
	foundExtracting := false
	for _, status := range extractStatusChanges {
		if status == ExtractStatusExtracting {
			foundExtracting = true
			break
		}
	}
	if !foundExtracting {
		t.Error("Expected ExtractStatusExtracting in status changes")
	}

	// Verify that we reached ExtractStatusError
	foundError := false
	for _, status := range extractStatusChanges {
		if status == ExtractStatusError {
			foundError = true
			break
		}
	}
	if !foundError {
		t.Error("Expected ExtractStatusError in status changes")
	}
}

// TestExtractStatus tests the ExtractStatus constants
func TestExtractStatus(t *testing.T) {
	tests := []struct {
		status   ExtractStatus
		expected string
	}{
		{ExtractStatusNone, ""},
		{ExtractStatusQueued, "queued"},
		{ExtractStatusExtracting, "extracting"},
		{ExtractStatusDone, "done"},
		{ExtractStatusError, "error"},
	}

	for _, tt := range tests {
		t.Run(string(tt.status), func(t *testing.T) {
			if string(tt.status) != tt.expected {
				t.Errorf("ExtractStatus %v = %q, want %q", tt.status, string(tt.status), tt.expected)
			}
		})
	}
}

// TestProgress_ExtractFields tests the ExtractStatus and ExtractProgress fields in Progress struct
func TestProgress_ExtractFields(t *testing.T) {
	progress := &Progress{
		ExtractStatus:   ExtractStatusExtracting,
		ExtractProgress: 50,
	}

	if progress.ExtractStatus != ExtractStatusExtracting {
		t.Errorf("ExtractStatus = %v, want %v", progress.ExtractStatus, ExtractStatusExtracting)
	}
	if progress.ExtractProgress != 50 {
		t.Errorf("ExtractProgress = %v, want %v", progress.ExtractProgress, 50)
	}

	// Test status transitions
	progress.ExtractStatus = ExtractStatusDone
	progress.ExtractProgress = 100
	if progress.ExtractStatus != ExtractStatusDone {
		t.Errorf("ExtractStatus after update = %v, want %v", progress.ExtractStatus, ExtractStatusDone)
	}
	if progress.ExtractProgress != 100 {
		t.Errorf("ExtractProgress after update = %v, want %v", progress.ExtractProgress, 100)
	}
}

// TestProgress_MultiPartFields tests the multi-part archive fields in Progress struct
func TestProgress_MultiPartFields(t *testing.T) {
	progress := &Progress{
		ExtractStatus:     ExtractStatusWaitingParts,
		MultiPartBaseName: "/path/to/archive.7z",
		MultiPartNumber:   1,
		MultiPartIsFirst:  true,
	}

	if progress.ExtractStatus != ExtractStatusWaitingParts {
		t.Errorf("ExtractStatus = %v, want %v", progress.ExtractStatus, ExtractStatusWaitingParts)
	}
	if progress.MultiPartBaseName != "/path/to/archive.7z" {
		t.Errorf("MultiPartBaseName = %v, want %v", progress.MultiPartBaseName, "/path/to/archive.7z")
	}
	if progress.MultiPartNumber != 1 {
		t.Errorf("MultiPartNumber = %v, want %v", progress.MultiPartNumber, 1)
	}
	if !progress.MultiPartIsFirst {
		t.Error("MultiPartIsFirst should be true")
	}

	// Test second part
	progress2 := &Progress{
		ExtractStatus:     ExtractStatusWaitingParts,
		MultiPartBaseName: "/path/to/archive.7z",
		MultiPartNumber:   2,
		MultiPartIsFirst:  false,
	}

	if progress2.MultiPartNumber != 2 {
		t.Errorf("MultiPartNumber = %v, want %v", progress2.MultiPartNumber, 2)
	}
	if progress2.MultiPartIsFirst {
		t.Error("MultiPartIsFirst should be false")
	}
}

// TestExtractStatus_WaitingParts tests the new ExtractStatusWaitingParts status
func TestExtractStatus_WaitingParts(t *testing.T) {
	if ExtractStatusWaitingParts != "waitingParts" {
		t.Errorf("ExtractStatusWaitingParts = %v, want %v", ExtractStatusWaitingParts, "waitingParts")
	}
}

// createTestArchiveWithMultipleFiles creates a test zip file with multiple files
func createTestArchiveWithMultipleFiles(path string, count int) error {
	file, err := os.Create(path)
	if err != nil {
		return err
	}
	defer file.Close()

	zipWriter := zip.NewWriter(file)
	defer zipWriter.Close()

	for i := 0; i < count; i++ {
		w, err := zipWriter.Create("test_" + strconv.Itoa(i) + ".txt")
		if err != nil {
			return err
		}
		_, err = w.Write([]byte("test content " + strconv.Itoa(i)))
		if err != nil {
			return err
		}
	}
	return nil
}

// startTestArchiveServer starts a simple HTTP server that serves a zip file
func startTestArchiveServer(zipPath string) net.Listener {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		panic(err)
	}

	go func() {
		gohttp.Serve(listener, gohttp.HandlerFunc(func(w gohttp.ResponseWriter, r *gohttp.Request) {
			file, err := os.Open(zipPath)
			if err != nil {
				gohttp.Error(w, err.Error(), gohttp.StatusInternalServerError)
				return
			}
			defer file.Close()

			stat, _ := file.Stat()
			w.Header().Set("Content-Type", "application/zip")
			w.Header().Set("Content-Length", strconv.FormatInt(stat.Size(), 10))
			io.Copy(w, file)
		}))
	}()

	return listener
}

// createTestArchive creates a simple test zip file for testing
func createTestArchive(path string) error {
	file, err := os.Create(path)
	if err != nil {
		return err
	}
	defer file.Close()

	// Create a simple zip archive
	zipWriter := zip.NewWriter(file)
	defer zipWriter.Close()

	// Add a test file
	w, err := zipWriter.Create("test.txt")
	if err != nil {
		return err
	}
	_, err = w.Write([]byte("test content"))
	return err
}

func TestDownloader_Close(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}

	// Close should not error
	err := downloader.Close()
	if err != nil {
		t.Errorf("Close() unexpected error: %v", err)
	}

	// Calling Close again should not panic
	err = downloader.Close()
	if err != nil {
		t.Errorf("Close() second call unexpected error: %v", err)
	}
}

func TestDownloader_DeleteAll(t *testing.T) {
	url, opts := batchHTTPFixture(t)

	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// Create multiple tasks
	taskCount := 3
	wait := expectBatchDone(t, downloader, taskCount)

	for i := 0; i < taskCount; i++ {
		req := &base.Request{
			URL: url,
		}
		_, err := downloader.CreateDirect(req, &base.Options{
			Path: opts.Path,
			Name: test.DownloadName,
			Extra: http.OptsExtra{
				Connections: 4,
			},
		})
		if err != nil {
			t.Fatal(err)
		}
	}

	wait()

	// Verify tasks were created
	if len(downloader.GetTasks()) != taskCount {
		t.Errorf("Expected %d tasks, got %d", taskCount, len(downloader.GetTasks()))
	}

	// Delete all tasks with nil filter
	err := downloader.Delete(nil, true)
	if err != nil {
		t.Errorf("Delete(nil) unexpected error: %v", err)
	}

	// Verify all tasks are deleted
	if len(downloader.GetTasks()) != 0 {
		t.Errorf("All tasks should be deleted, got %d remaining", len(downloader.GetTasks()))
	}
}

func TestDownloader_ProtocolConfigNotExist(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// Test getting a protocol config that doesn't exist
	var unknownCfg map[string]any
	exists := downloader.getProtocolConfig("unknown-protocol", &unknownCfg)
	if exists {
		t.Errorf("getProtocolConfig() for unknown protocol should return false")
	}
}

func TestTaskFilter_IsEmpty(t *testing.T) {
	tests := []struct {
		name     string
		filter   *TaskFilter
		expected bool
	}{
		{
			name:     "nil IDs, Statuses, NotStatuses",
			filter:   &TaskFilter{},
			expected: true,
		},
		{
			name:     "empty IDs only",
			filter:   &TaskFilter{IDs: []string{}},
			expected: true,
		},
		{
			name:     "non-empty IDs",
			filter:   &TaskFilter{IDs: []string{"id1"}},
			expected: false,
		},
		{
			name:     "non-empty Statuses",
			filter:   &TaskFilter{Statuses: []base.Status{base.DownloadStatusDone}},
			expected: false,
		},
		{
			name:     "non-empty NotStatuses",
			filter:   &TaskFilter{NotStatuses: []base.Status{base.DownloadStatusError}},
			expected: false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			result := tt.filter.IsEmpty()
			if result != tt.expected {
				t.Errorf("TaskFilter.IsEmpty() = %v, want %v", result, tt.expected)
			}
		})
	}
}

// Tests for multi-part archive collection functions
func TestDownloader_CollectSequentialFiles(t *testing.T) {
	tempDir, err := os.MkdirTemp("", "collect_sequential_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create test files for 7z multi-part pattern (archive.7z.001, .002, .003)
	for i := 1; i <= 3; i++ {
		path := filepath.Join(tempDir, fmt.Sprintf("archive.7z.%03d", i))
		if err := os.WriteFile(path, []byte("test"), 0644); err != nil {
			t.Fatal(err)
		}
	}

	downloader := NewDownloader(nil)
	files := downloader.collectSequentialFiles(tempDir, "archive.7z", ".%03d")

	if len(files) != 3 {
		t.Errorf("collectSequentialFiles() = %d files, want 3", len(files))
	}

	// Verify files are in order
	for i, file := range files {
		expected := filepath.Join(tempDir, fmt.Sprintf("archive.7z.%03d", i+1))
		if file != expected {
			t.Errorf("files[%d] = %q, want %q", i, file, expected)
		}
	}
}

func TestDownloader_CollectSequentialFiles_NoFiles(t *testing.T) {
	tempDir, err := os.MkdirTemp("", "collect_sequential_empty_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	downloader := NewDownloader(nil)
	files := downloader.collectSequentialFiles(tempDir, "archive.7z", ".%03d")

	if len(files) != 0 {
		t.Errorf("collectSequentialFiles() = %d files, want 0", len(files))
	}
}

func TestDownloader_CollectRarNewStyleFiles(t *testing.T) {
	tempDir, err := os.MkdirTemp("", "collect_rar_new_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create test files with double-digit format
	for i := 1; i <= 3; i++ {
		path := filepath.Join(tempDir, fmt.Sprintf("archive.part%02d.rar", i))
		if err := os.WriteFile(path, []byte("test"), 0644); err != nil {
			t.Fatal(err)
		}
	}

	downloader := NewDownloader(nil)
	files := downloader.collectRarNewStyleFiles(tempDir, "archive")

	if len(files) != 3 {
		t.Errorf("collectRarNewStyleFiles() = %d files, want 3", len(files))
	}
}

func TestDownloader_CollectRarNewStyleFiles_SingleDigit(t *testing.T) {
	tempDir, err := os.MkdirTemp("", "collect_rar_single_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create test files with single-digit format
	for i := 1; i <= 2; i++ {
		path := filepath.Join(tempDir, fmt.Sprintf("archive.part%d.rar", i))
		if err := os.WriteFile(path, []byte("test"), 0644); err != nil {
			t.Fatal(err)
		}
	}

	downloader := NewDownloader(nil)
	files := downloader.collectRarNewStyleFiles(tempDir, "archive")

	if len(files) != 2 {
		t.Errorf("collectRarNewStyleFiles() = %d files, want 2", len(files))
	}
}

func TestDownloader_CollectRarOldStyleFiles(t *testing.T) {
	tempDir, err := os.MkdirTemp("", "collect_rar_old_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create .rar file
	rarPath := filepath.Join(tempDir, "archive.rar")
	if err := os.WriteFile(rarPath, []byte("test"), 0644); err != nil {
		t.Fatal(err)
	}

	// Create .r00, .r01, .r02 files
	for i := 0; i <= 2; i++ {
		path := filepath.Join(tempDir, fmt.Sprintf("archive.r%02d", i))
		if err := os.WriteFile(path, []byte("test"), 0644); err != nil {
			t.Fatal(err)
		}
	}

	downloader := NewDownloader(nil)
	files := downloader.collectRarOldStyleFiles(tempDir, "archive")

	// Should have 4 files: .rar + .r00 + .r01 + .r02
	if len(files) != 4 {
		t.Errorf("collectRarOldStyleFiles() = %d files, want 4", len(files))
	}

	// First file should be .rar
	if files[0] != rarPath {
		t.Errorf("First file should be .rar, got %q", files[0])
	}
}

func TestDownloader_CollectZipSplitFiles(t *testing.T) {
	tempDir, err := os.MkdirTemp("", "collect_zip_split_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create .z01, .z02 files
	for i := 1; i <= 2; i++ {
		path := filepath.Join(tempDir, fmt.Sprintf("archive.z%02d", i))
		if err := os.WriteFile(path, []byte("test"), 0644); err != nil {
			t.Fatal(err)
		}
	}

	// Create .zip file
	zipPath := filepath.Join(tempDir, "archive.zip")
	if err := os.WriteFile(zipPath, []byte("test"), 0644); err != nil {
		t.Fatal(err)
	}

	downloader := NewDownloader(nil)
	files := downloader.collectZipSplitFiles(tempDir, "archive")

	// Should have 3 files: .z01 + .z02 + .zip
	if len(files) != 3 {
		t.Errorf("collectZipSplitFiles() = %d files, want 3", len(files))
	}

	// Last file should be .zip
	if files[len(files)-1] != zipPath {
		t.Errorf("Last file should be .zip, got %q", files[len(files)-1])
	}
}

func TestDownloader_CollectMultiPartFiles(t *testing.T) {
	tempDir, err := os.MkdirTemp("", "collect_multipart_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Test with 7z pattern
	t.Run("7z pattern", func(t *testing.T) {
		subDir := filepath.Join(tempDir, "7z")
		if err := os.MkdirAll(subDir, 0755); err != nil {
			t.Fatal(err)
		}

		for i := 1; i <= 2; i++ {
			path := filepath.Join(subDir, fmt.Sprintf("archive.7z.%03d", i))
			if err := os.WriteFile(path, []byte("test"), 0644); err != nil {
				t.Fatal(err)
			}
		}

		downloader := NewDownloader(nil)
		firstPart := filepath.Join(subDir, "archive.7z.001")
		files := downloader.collectMultiPartFiles(firstPart)

		if len(files) != 2 {
			t.Errorf("collectMultiPartFiles(7z) = %d files, want 2", len(files))
		}
	})

	// Test with RAR new style pattern
	t.Run("RAR new style pattern", func(t *testing.T) {
		subDir := filepath.Join(tempDir, "rar_new")
		if err := os.MkdirAll(subDir, 0755); err != nil {
			t.Fatal(err)
		}

		for i := 1; i <= 2; i++ {
			path := filepath.Join(subDir, fmt.Sprintf("archive.part%02d.rar", i))
			if err := os.WriteFile(path, []byte("test"), 0644); err != nil {
				t.Fatal(err)
			}
		}

		downloader := NewDownloader(nil)
		firstPart := filepath.Join(subDir, "archive.part01.rar")
		files := downloader.collectMultiPartFiles(firstPart)

		if len(files) != 2 {
			t.Errorf("collectMultiPartFiles(RAR new) = %d files, want 2", len(files))
		}
	})

	// Test with ZIP multi-part pattern
	t.Run("ZIP multi-part pattern", func(t *testing.T) {
		subDir := filepath.Join(tempDir, "zip")
		if err := os.MkdirAll(subDir, 0755); err != nil {
			t.Fatal(err)
		}

		for i := 1; i <= 3; i++ {
			path := filepath.Join(subDir, fmt.Sprintf("archive.zip.%03d", i))
			if err := os.WriteFile(path, []byte("test"), 0644); err != nil {
				t.Fatal(err)
			}
		}

		downloader := NewDownloader(nil)
		firstPart := filepath.Join(subDir, "archive.zip.001")
		files := downloader.collectMultiPartFiles(firstPart)

		if len(files) != 3 {
			t.Errorf("collectMultiPartFiles(ZIP) = %d files, want 3", len(files))
		}
	})
}

func TestDownloader_CheckAllMultiPartTasksDone(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	tempDir, err := os.MkdirTemp("", "check_multipart_done_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create tasks with multi-part base name
	baseName := "archive.7z"

	// Create task 1 - done
	task1 := &Task{
		ID:     "task1",
		Status: base.DownloadStatusDone,
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: baseName + ".001"}},
			},
		},
		Progress: &Progress{},
	}
	initTask(task1)

	// Create task 2 - done
	task2 := &Task{
		ID:     "task2",
		Status: base.DownloadStatusDone,
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: baseName + ".002"}},
			},
		},
		Progress: &Progress{},
	}
	initTask(task2)

	downloader.lock.Lock()
	downloader.tasks = []*Task{task1, task2}
	downloader.lock.Unlock()

	// All tasks are done
	basePath := filepath.Join(tempDir, baseName)
	allDone, missing := downloader.checkAllMultiPartTasksDone(basePath)
	if !allDone {
		t.Errorf("checkAllMultiPartTasksDone() = false, want true; missing: %v", missing)
	}

	// Set task2 to running
	task2.updateStatus(base.DownloadStatusRunning)
	allDone, missing = downloader.checkAllMultiPartTasksDone(basePath)
	if allDone {
		t.Error("checkAllMultiPartTasksDone() = true, want false")
	}
	if len(missing) == 0 {
		t.Error("Expected missing parts to be reported")
	}
}

func TestDownloader_CheckAllMultiPartTasksDone_NoRelatedTasks(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// No tasks exist
	allDone, missing := downloader.checkAllMultiPartTasksDone("/some/path/archive.7z")
	if allDone {
		t.Error("checkAllMultiPartTasksDone() = true, want false with no related tasks")
	}
	if len(missing) == 0 {
		t.Error("Expected missing message")
	}
}

func TestDownloader_TryClaimMultiPartExtraction(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	tempDir, err := os.MkdirTemp("", "extraction_progress_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	baseName := "archive.7z"
	// GetMultiPartArchiveBaseName returns filepath.Join(dir, baseName)
	fullBaseName := filepath.Join(tempDir, baseName)

	// Create tasks
	task1 := &Task{
		ID:     "task1",
		Status: base.DownloadStatusDone,
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: baseName + ".001", Path: ""}},
			},
		},
		Progress: &Progress{ExtractStatus: ExtractStatusNone},
	}
	initTask(task1)

	task2 := &Task{
		ID:     "task2",
		Status: base.DownloadStatusDone,
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: baseName + ".002", Path: ""}},
			},
		},
		Progress: &Progress{ExtractStatus: ExtractStatusNone},
	}
	initTask(task2)

	downloader.lock.Lock()
	downloader.tasks = []*Task{task1, task2}
	downloader.lock.Unlock()

	// Task1 should be able to claim extraction (no one has claimed yet)
	if !downloader.tryClaimMultiPartExtraction(task1, fullBaseName) {
		t.Error("tryClaimMultiPartExtraction() = false, want true (first claim)")
	}
	// task1's status should now be Queued
	if task1.Progress.ExtractStatus != ExtractStatusQueued {
		t.Errorf("task1.ExtractStatus = %v, want %v", task1.Progress.ExtractStatus, ExtractStatusQueued)
	}

	// Task2 should NOT be able to claim (task1 already claimed via sync.Map)
	if downloader.tryClaimMultiPartExtraction(task2, fullBaseName) {
		t.Error("tryClaimMultiPartExtraction() = true, want false (already claimed)")
	}

	// Release the claim
	downloader.releaseMultiPartExtractionClaim(fullBaseName)

	// Now task2 CAN claim (claim was released)
	if !downloader.tryClaimMultiPartExtraction(task2, fullBaseName) {
		t.Error("tryClaimMultiPartExtraction() = false, want true (claim was released)")
	}
}

func TestDownloader_HandleExtractionResult_Success(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	tempDir, err := os.MkdirTemp("", "extraction_result_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create a test archive file
	archivePath := filepath.Join(tempDir, "test.zip")
	if err := os.WriteFile(archivePath, []byte("test"), 0644); err != nil {
		t.Fatal(err)
	}

	task := &Task{
		ID: "test-task",
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: "test.zip"}},
			},
		},
		Progress: &Progress{},
	}
	initTask(task)

	// Test successful extraction
	downloader.handleExtractionResult(task, nil, []string{archivePath}, false)

	if task.Progress.ExtractStatus != ExtractStatusDone {
		t.Errorf("ExtractStatus = %v, want %v", task.Progress.ExtractStatus, ExtractStatusDone)
	}
	if task.Progress.ExtractProgress != 100 {
		t.Errorf("ExtractProgress = %d, want 100", task.Progress.ExtractProgress)
	}

	// Archive should still exist (deleteAfterExtract=false)
	if _, err := os.Stat(archivePath); os.IsNotExist(err) {
		t.Error("Archive should still exist when deleteAfterExtract=false")
	}
}

func TestDownloader_HandleExtractionResult_WithDelete(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	tempDir, err := os.MkdirTemp("", "extraction_delete_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create test archive files
	archivePath1 := filepath.Join(tempDir, "test.7z.001")
	archivePath2 := filepath.Join(tempDir, "test.7z.002")
	if err := os.WriteFile(archivePath1, []byte("test"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(archivePath2, []byte("test"), 0644); err != nil {
		t.Fatal(err)
	}

	task := &Task{
		ID: "test-task",
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: "test.7z.001"}},
			},
		},
		Progress: &Progress{},
	}
	initTask(task)

	// Test successful extraction with delete
	downloader.handleExtractionResult(task, nil, []string{archivePath1, archivePath2}, true)

	if task.Progress.ExtractStatus != ExtractStatusDone {
		t.Errorf("ExtractStatus = %v, want %v", task.Progress.ExtractStatus, ExtractStatusDone)
	}

	// Archives should be deleted
	if _, err := os.Stat(archivePath1); !os.IsNotExist(err) {
		t.Error("Archive 1 should be deleted when deleteAfterExtract=true")
	}
	if _, err := os.Stat(archivePath2); !os.IsNotExist(err) {
		t.Error("Archive 2 should be deleted when deleteAfterExtract=true")
	}
}

func TestDownloader_HandleExtractionResult_Error(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	tempDir, err := os.MkdirTemp("", "extraction_error_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	task := &Task{
		ID: "test-task",
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: "test.zip"}},
			},
		},
		Progress: &Progress{},
	}
	initTask(task)

	// Test failed extraction
	extractErr := fmt.Errorf("extraction failed")
	downloader.handleExtractionResult(task, extractErr, nil, false)

	if task.Progress.ExtractStatus != ExtractStatusError {
		t.Errorf("ExtractStatus = %v, want %v", task.Progress.ExtractStatus, ExtractStatusError)
	}
}

func TestDownloader_UpdateMultiPartTasksStatus(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	tempDir, err := os.MkdirTemp("", "update_status_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create source task with multi-part base name
	sourceTask := &Task{
		ID: "source",
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: "archive.7z.001"}},
			},
		},
		Progress: &Progress{MultiPartBaseName: "archive.7z"},
	}
	initTask(sourceTask)

	// Create related task
	relatedTask := &Task{
		ID: "related",
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: "archive.7z.002"}},
			},
		},
		Progress: &Progress{MultiPartBaseName: "archive.7z"},
	}
	initTask(relatedTask)

	// Create unrelated task
	unrelatedTask := &Task{
		ID: "unrelated",
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: "other.7z.001"}},
			},
		},
		Progress: &Progress{MultiPartBaseName: "other.7z"},
	}
	initTask(unrelatedTask)

	downloader.lock.Lock()
	downloader.tasks = []*Task{sourceTask, relatedTask, unrelatedTask}
	downloader.lock.Unlock()

	// Test successful extraction
	downloader.updateMultiPartTasksStatus(sourceTask, nil)

	if relatedTask.Progress.ExtractStatus != ExtractStatusDone {
		t.Errorf("Related task ExtractStatus = %v, want %v", relatedTask.Progress.ExtractStatus, ExtractStatusDone)
	}
	if relatedTask.Progress.ExtractProgress != 100 {
		t.Errorf("Related task ExtractProgress = %d, want 100", relatedTask.Progress.ExtractProgress)
	}
	if unrelatedTask.Progress.ExtractStatus == ExtractStatusDone {
		t.Error("Unrelated task should not be updated")
	}
}

func TestDownloader_UpdateMultiPartTasksStatus_WithError(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	tempDir, err := os.MkdirTemp("", "update_error_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create source task with multi-part base name
	sourceTask := &Task{
		ID: "source",
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: "archive.7z.001"}},
			},
		},
		Progress: &Progress{MultiPartBaseName: "archive.7z"},
	}
	initTask(sourceTask)

	// Create related task
	relatedTask := &Task{
		ID: "related",
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: "archive.7z.002"}},
			},
		},
		Progress: &Progress{MultiPartBaseName: "archive.7z"},
	}
	initTask(relatedTask)

	downloader.lock.Lock()
	downloader.tasks = []*Task{sourceTask, relatedTask}
	downloader.lock.Unlock()

	// Test failed extraction
	downloader.updateMultiPartTasksStatus(sourceTask, fmt.Errorf("extraction failed"))

	if relatedTask.Progress.ExtractStatus != ExtractStatusError {
		t.Errorf("Related task ExtractStatus = %v, want %v", relatedTask.Progress.ExtractStatus, ExtractStatusError)
	}
	if relatedTask.Progress.ExtractProgress != 0 {
		t.Errorf("Related task ExtractProgress = %d, want 0", relatedTask.Progress.ExtractProgress)
	}
}

func TestDownloader_UpdateMultiPartTasksStatus_NoBaseName(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	tempDir, err := os.MkdirTemp("", "update_no_base_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create task without multi-part base name
	task := &Task{
		ID: "single",
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: "single.zip"}},
			},
		},
		Progress: &Progress{MultiPartBaseName: ""},
	}
	initTask(task)

	downloader.lock.Lock()
	downloader.tasks = []*Task{task}
	downloader.lock.Unlock()

	// Should not panic or error
	downloader.updateMultiPartTasksStatus(task, nil)
}

func TestDownloader_CheckMultiPartArchiveReady(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	tempDir, err := os.MkdirTemp("", "check_ready_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	baseName := "archive.7z"
	fileName := baseName + ".001"
	filePath := filepath.Join(tempDir, fileName)

	// Create tasks
	task := &Task{
		ID:     "task1",
		Status: base.DownloadStatusDone,
		Meta: &fetcher.FetcherMeta{
			Opts: &base.Options{Path: tempDir},
			Res: &base.Resource{
				Files: []*base.FileInfo{{Name: fileName}},
			},
		},
		Progress: &Progress{},
	}
	initTask(task)
	downloader.lock.Lock()
	downloader.tasks = []*Task{task}
	downloader.lock.Unlock()

	partInfo := getArchivePartInfo(filePath)
	ready, missing := downloader.checkMultiPartArchiveReady(filePath, tempDir, partInfo)

	if !ready {
		t.Errorf("checkMultiPartArchiveReady() = false, want true; missing: %v", missing)
	}
}

func TestDownloader_CheckMultiPartArchiveReady_EmptyBaseName(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// Use a non-multi-part file path
	partInfo := getArchivePartInfo("/some/regular.zip")
	ready, _ := downloader.checkMultiPartArchiveReady("/some/regular.zip", "/dest", partInfo)

	// Should return true for non-multi-part files
	if !ready {
		t.Error("checkMultiPartArchiveReady() should return true for non-multi-part files")
	}
}

// startTestTorrentServer starts a simple HTTP server that serves a torrent file
func startTestTorrentServer(torrentPath string) net.Listener {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		panic(err)
	}

	server := &gohttp.Server{
		Handler: gohttp.HandlerFunc(func(w gohttp.ResponseWriter, r *gohttp.Request) {
			data, err := os.ReadFile(torrentPath)
			if err != nil {
				w.WriteHeader(gohttp.StatusInternalServerError)
				return
			}
			w.Header().Set("Content-Type", "application/x-bittorrent")
			w.Header().Set("Content-Disposition", "attachment; filename=ubuntu.torrent")
			w.Write(data)
		}),
	}
	go server.Serve(listener)
	return listener
}

// TestDownloader_AutoTorrent tests the auto-torrent functionality
// When a .torrent file is downloaded with AutoTorrent enabled, it should automatically create a BT task
func TestDownloader_AutoTorrent(t *testing.T) {
	// Path to the test torrent file
	torrentPath := "../../internal/protocol/bt/testdata/ubuntu-22.04-live-server-amd64.iso.torrent"
	if _, err := os.Stat(torrentPath); os.IsNotExist(err) {
		t.Skip("Test torrent file not found, skipping test")
	}

	// Start a simple HTTP server to serve the torrent file
	server := startTestTorrentServer(torrentPath)
	defer server.Close()

	// Create a temporary directory for the test
	tempDir, err := os.MkdirTemp("", "auto_torrent_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create downloader
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		// Delete all tasks before clearing to avoid panic from BT tasks trying to access deleted resources
		downloader.Delete(nil, true)
		downloader.Clear()
	}()

	// Track created tasks
	btTaskCreated := make(chan struct{}, 1)
	var originalTaskId string

	downloader.Listener(func(event *Event) {
		if event.Key == EventKeyStart {
			// A new task started - if it's not the original, it's the BT task
			if event.Task != nil && event.Task.ID != originalTaskId && originalTaskId != "" {
				select {
				case btTaskCreated <- struct{}{}:
				default:
				}
			}
		}
	})

	// Create request to download the torrent file
	req := &base.Request{
		URL: "http://" + server.Addr().String() + "/ubuntu.torrent",
	}

	// Create task with AutoTorrent enabled
	downloadDir := tempDir + "/downloads"
	originalTaskId, err = downloader.CreateDirect(req, &base.Options{
		Path: downloadDir,
		Name: "ubuntu.TORRENT",
		Extra: http.OptsExtra{
			Connections: 1,
			AutoTorrent: util.BoolPtr(true),
		},
	})
	if err != nil {
		t.Fatal(err)
	}

	t.Logf("Original task ID: %s", originalTaskId)

	// Wait for BT task to be created (with timeout)
	select {
	case <-btTaskCreated:
		t.Log("BT task created")
	case <-time.After(10 * time.Second):
		t.Log("Timeout waiting for BT task creation")
	}

	// Give a small buffer for task creation to complete
	time.Sleep(200 * time.Millisecond)

	// Verify that a BT task was created
	tasks := downloader.GetTasks()

	// At minimum, we should have 2 tasks: the original torrent download and the BT task
	if len(tasks) < 2 {
		t.Errorf("Expected at least 2 tasks (torrent download + BT task), got %d", len(tasks))
	} else {
		t.Logf("Successfully created %d tasks", len(tasks))
	}
}

// TestDownloader_AutoTorrentWithDelete tests the auto-torrent with DeleteTorrentAfterDownload option
func TestDownloader_AutoTorrentWithDelete(t *testing.T) {
	// Path to the test torrent file
	torrentPath := "../../internal/protocol/bt/testdata/ubuntu-22.04-live-server-amd64.iso.torrent"
	if _, err := os.Stat(torrentPath); os.IsNotExist(err) {
		t.Skip("Test torrent file not found, skipping test")
	}

	// Start a simple HTTP server to serve the torrent file
	server := startTestTorrentServer(torrentPath)
	defer server.Close()

	// Create a temporary directory for the test
	tempDir, err := os.MkdirTemp("", "auto_torrent_delete_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create downloader
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		// Delete all tasks before clearing to avoid panic from BT tasks trying to access deleted resources
		downloader.Delete(nil, true)
		downloader.Clear()
	}()

	// Track task events
	var originalTaskId string
	originalTaskDeleted := make(chan struct{}, 1)
	btTaskCreated := make(chan struct{}, 1)

	downloader.Listener(func(event *Event) {
		if event.Key == EventKeyStart {
			// BT task was created and started
			if event.Task != nil && event.Task.ID != originalTaskId && originalTaskId != "" {
				select {
				case btTaskCreated <- struct{}{}:
				default:
				}
			}
		}
		if event.Key == EventKeyDelete {
			// Check if the deleted task is the original torrent task
			if event.Task != nil && event.Task.ID == originalTaskId {
				select {
				case originalTaskDeleted <- struct{}{}:
				default:
				}
			}
		}
	})

	// Create request to download the torrent file
	req := &base.Request{
		URL: "http://" + server.Addr().String() + "/ubuntu.torrent",
	}

	// Create task with AutoTorrent and DeleteTorrentAfterDownload enabled
	downloadDir := tempDir + "/downloads"
	originalTaskId, err = downloader.CreateDirect(req, &base.Options{
		Path: downloadDir,
		Name: "ubuntu.torrent",
		Extra: http.OptsExtra{
			Connections:                1,
			AutoTorrent:                util.BoolPtr(true),
			DeleteTorrentAfterDownload: util.BoolPtr(true),
		},
	})
	if err != nil {
		t.Fatal(err)
	}

	t.Logf("Original task ID: %s", originalTaskId)

	// Wait for original task to be deleted (this happens after BT task is created)
	select {
	case <-originalTaskDeleted:
		t.Log("Original torrent task was deleted as expected")
	case <-time.After(10 * time.Second):
		// Check manually if the task still exists
		originalTask := downloader.GetTask(originalTaskId)
		if originalTask != nil {
			t.Error("Original torrent task should have been deleted but still exists")
		} else {
			t.Log("Original torrent task was deleted (detected via GetTask)")
		}
	}

	// Give a moment for BT task creation
	time.Sleep(200 * time.Millisecond)

	// Verify that original task is deleted and BT task exists
	originalTask := downloader.GetTask(originalTaskId)
	if originalTask != nil {
		t.Error("Original torrent task should have been deleted")
	}

	// Verify remaining tasks (should have at least the BT task)
	tasks := downloader.GetTasks()
	t.Logf("Remaining tasks: %d", len(tasks))

	// At least one task should remain (the BT task)
	if len(tasks) == 0 {
		t.Error("Expected at least one task (BT task) to remain")
	}

	// None of the remaining tasks should be the original torrent task
	for _, task := range tasks {
		if task.ID == originalTaskId {
			t.Error("Original torrent task should have been deleted")
		}
	}
}

// TestDownloader_AutoTorrentDisabled tests that auto-torrent does not create BT task when disabled
func TestDownloader_AutoTorrentDisabled(t *testing.T) {
	// Path to the test torrent file
	torrentPath := "../../internal/protocol/bt/testdata/ubuntu-22.04-live-server-amd64.iso.torrent"
	if _, err := os.Stat(torrentPath); os.IsNotExist(err) {
		t.Skip("Test torrent file not found, skipping test")
	}

	// Start a simple HTTP server to serve the torrent file
	server := startTestTorrentServer(torrentPath)
	defer server.Close()

	// Create a temporary directory for the test
	tempDir, err := os.MkdirTemp("", "auto_torrent_disabled_test")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(tempDir)

	// Create downloader
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		downloader.Delete(nil, true)
		downloader.Clear()
	}()

	// Track task completion
	taskDone := make(chan struct{}, 1)

	downloader.Listener(func(event *Event) {
		if event.Key == EventKeyDone {
			select {
			case taskDone <- struct{}{}:
			default:
			}
		}
	})

	// Create request to download the torrent file
	req := &base.Request{
		URL: "http://" + server.Addr().String() + "/ubuntu.torrent",
	}

	// Create task with AutoTorrent explicitly disabled
	downloadDir := tempDir + "/downloads"
	_, err = downloader.CreateDirect(req, &base.Options{
		Path: downloadDir,
		Name: "ubuntu.torrent",
		Extra: http.OptsExtra{
			Connections: 1,
			AutoTorrent: util.BoolPtr(false),
		},
	})
	if err != nil {
		t.Fatal(err)
	}

	// Wait for task to complete
	select {
	case <-taskDone:
		// Task completed
	case <-time.After(10 * time.Second):
		t.Fatal("Timeout waiting for task to complete")
	}

	// Give a small buffer
	time.Sleep(200 * time.Millisecond)

	// Verify that only 1 task exists (no BT task was created)
	tasks := downloader.GetTasks()
	if len(tasks) != 1 {
		t.Errorf("Expected exactly 1 task (torrent download only), got %d", len(tasks))
	}

	// Verify the torrent file was downloaded
	torrentFilePath := downloadDir + "/ubuntu.torrent"
	if _, err := os.Stat(torrentFilePath); os.IsNotExist(err) {
		t.Error("Torrent file should have been downloaded")
	}
}

func TestDownloader_PatchTask_HTTP(t *testing.T) {
	listener := test.StartTestFileServer()
	defer listener.Close()

	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	req := &base.Request{
		URL: "http://" + listener.Addr().String() + "/" + test.BuildName,
		Extra: &http.OptsExtra{
			Connections: 2,
		},
		Labels: map[string]string{
			"test": "value1",
		},
	}
	opts := &base.Options{
		Path: test.Dir,
		Name: test.DownloadName,
	}

	// Create task but don't start it yet
	taskId, err := downloader.CreateDirect(req, opts)
	if err != nil {
		t.Fatal(err)
	}

	// Pause the task immediately
	if err := downloader.Pause(&TaskFilter{IDs: []string{taskId}}); err != nil {
		t.Fatal(err)
	}

	// Patch the task with new labels
	patchReq := &base.Request{
		Labels: map[string]string{
			"test":   "value2",
			"newKey": "newValue",
		},
	}

	if err := downloader.Patch(taskId, patchReq, nil); err != nil {
		t.Fatal(err)
	}

	// Verify the patch was applied
	task := downloader.GetTask(taskId)
	if task == nil {
		t.Fatal("task not found")
	}

	if task.Meta.Req.Labels["test"] != "value2" {
		t.Errorf("PatchTask() label 'test' = %v, want %v", task.Meta.Req.Labels["test"], "value2")
	}
	if task.Meta.Req.Labels["newKey"] != "newValue" {
		t.Errorf("PatchTask() label 'newKey' = %v, want %v", task.Meta.Req.Labels["newKey"], "newValue")
	}

	// Clean up
	downloader.Delete(&TaskFilter{IDs: []string{taskId}}, true)
}

func TestDownloader_PatchTask_NotFound(t *testing.T) {
	downloader := NewDownloader(nil)
	if err := downloader.Setup(); err != nil {
		t.Fatal(err)
	}
	defer downloader.Clear()

	// Try to patch a non-existent task
	patchReq := &base.Request{
		Labels: map[string]string{
			"test": "value",
		},
	}

	err := downloader.Patch("non-existent-id", patchReq, nil)
	if err != ErrTaskNotFound {
		t.Errorf("Patch() error = %v, want %v", err, ErrTaskNotFound)
	}
}
