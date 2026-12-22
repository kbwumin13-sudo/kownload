package qbtrial

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
)

func TestVerifiedExportScope(t *testing.T) {
	for _, private := range []bool{true, false} {
		raw, err := bencode.Marshal(metainfo.Info{Private: &private, Name: "file", Length: 1, PieceLength: 1, Pieces: make([]byte, 20)})
		if err != nil {
			t.Fatal(err)
		}
		mi := &metainfo.MetaInfo{InfoBytes: raw, Announce: "https://extra.invalid/announce", UrlList: []string{"https://mirror.invalid"}}
		var buf bytes.Buffer
		if err = mi.Write(&buf); err != nil {
			t.Fatal(err)
		}
		approved := "magnet:?xt=urn:btih:" + mi.HashInfoBytes().String() + "&tr=https%3A%2F%2Foriginal.invalid%2Fannounce"
		if validatedExport(approved+"&x.pe=127.0.0.1:1", buf.Bytes()) != nil || validatedExport("magnet:?xt=urn:btih:"+strings.Repeat("a", 40), buf.Bytes()) != nil {
			t.Fatal("unexpected source or hash accepted")
		}
		restored := validatedExport(approved, buf.Bytes())
		if private {
			if restored != nil {
				t.Fatal("private magnet exported")
			}
			continue
		}
		actual, err := metainfo.Load(bytes.NewReader(restored))
		if err != nil || !bytes.Equal(actual.InfoBytes, raw) || actual.Announce != "https://original.invalid/announce" || len(actual.UrlList) > 0 || bytes.Contains(restored, []byte("extra.invalid")) {
			t.Fatal("export added a source or changed the metadata", err)
		}
	}
}
func TestSelectionAndOwnership(t *testing.T) {
	m := new(FetcherManager)
	f := m.Build().(*Fetcher)
	f.s = &session{Hash: strings.Repeat("a", 40)}
	f.meta.Opts = &base.Options{SelectFiles: []int{1}}
	files := []member{{Name: "data/a", Size: 3}, {Name: "data/b", Index: 1, Size: 7}}
	if err := f.publish(files, 10); err != nil || f.meta.Res.Size != 7 || f.meta.Res.Name != "data" {
		t.Fatal("bad selected length", err)
	}
	for _, bad := range []string{"../outside", "data/../other", "/abs", "other/file", "data/./file", "data\\file"} {
		files[1].Name = bad
		if err := f.publish(files, 10); !errors.Is(err, errScope) {
			t.Fatalf("accepted %q", bad)
		}
	}
	_, restore := m.Restore()
	old := restore(&fetcher.FetcherMeta{}, nil).(*Fetcher)
	if !errors.Is(old.Start(), errScope) || !errors.Is(old.ResolveTask(context.Background(), nil, nil), errScope) {
		t.Fatal("adopted an existing task")
	}
}
func TestRecoveryBudget(t *testing.T) {
	r := recovery{}
	at := time.Now()
	j := job{State: "downloading", Completed: 1 << 20, Remaining: 3 << 20}
	if r.due(&j, at) || r.due(&j, at.Add(time.Second)) || !r.due(&j, at.Add(2*time.Second)) {
		t.Fatal("disconnected grace")
	}
	j.Seeds = 1
	if r.due(&j, at.Add(22*time.Second)) || !r.due(&j, at.Add(23*time.Second)) {
		t.Fatal("silent grace")
	}
	j.Seeds = 2
	if r.due(&j, at.Add(time.Minute)) {
		t.Fatal("multiple sources")
	}
	j.Seeds = 0
	j.Completed++
	if r.due(&j, at.Add(time.Minute)) {
		t.Fatal("advancing transfer")
	}
	j.State = "stoppedDL"
	if r.due(&j, at.Add(2*time.Minute)) {
		t.Fatal("paused transfer")
	}
	j.State = "downloading"
	r.attempts = 1
	r.lastAttempt = r.high
	if r.due(&j, at.Add(3*time.Minute)) {
		t.Fatal("no new payload")
	}
	j.Completed += 512 << 10
	if r.due(&j, at.Add(3*time.Minute)) || !r.due(&j, at.Add(3*time.Minute+2*time.Second)) {
		t.Fatal("second productive disconnect lost")
	}
	r.attempts = 2
	if r.due(&j, at.Add(3*time.Minute)) {
		t.Fatal("repeated recovery")
	}
}

func TestJobIsolationAndNoFileDeletion(t *testing.T) {
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	s := &session{Hash: strings.Repeat("a", 40), Root: dir, SID: strings.Repeat("x", 32)}
	var lock sync.Mutex
	status := "downloading"
	var removed bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		lock.Lock()
		defer lock.Unlock()
		if c, e := r.Cookie("QBT_SID_" + strconv.Itoa(s.Port)); e != nil || c.Value != s.SID {
			t.Error("missing session")
		}
		switch r.URL.Path {
		case "/api/v2/torrents/info":
			_ = json.NewEncoder(w).Encode([]job{{Hash: s.Hash, State: status, SavePath: dir, Total: 2, Size: 2, Completed: 2, Progress: 1}})
		case "/api/v2/torrents/files":
			_ = json.NewEncoder(w).Encode([]member{{Name: "ok.bin", Size: 2, Progress: 1}})
		case "/api/v2/torrents/stop":
			status = "stoppedUP"
		case "/api/v2/torrents/delete":
			if r.FormValue("hashes") != s.Hash || r.FormValue("deleteFiles") != "false" {
				t.Error("unsafe remove")
			}
			removed = true
		default:
			t.Error("unexpected request")
			w.WriteHeader(404)
		}
	}))
	defer server.Close()
	s.Port = server.Listener.Addr().(*net.TCPAddr).Port
	s.client = server.Client()
	f := new(FetcherManager).Build().(*Fetcher)
	f.s = s
	f.meta.Opts = &base.Options{Path: dir}
	if err := f.publish([]member{{Name: "ok.bin", Size: 2}}, 2); err != nil {
		t.Fatal(err)
	}
	f.started = true
	// A pre-sized file and full byte count alone must never finish a task.
	if err := os.WriteFile(filepath.Join(dir, "ok.bin"), []byte("xx"), 0600); err != nil {
		t.Fatal(err)
	}
	if done, err := f.sample(); done || err != nil {
		t.Fatal("early completion", err)
	}
	lock.Lock()
	status = "stalledUP"
	lock.Unlock()
	if done, err := f.sample(); !done || err != nil {
		t.Fatal("missed engine completion", err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	if err := f.Start(); !errors.Is(err, context.Canceled) {
		t.Fatal("stale restart", err)
	}
	lock.Lock()
	defer lock.Unlock()
	if !removed {
		t.Fatal("did not release engine job")
	}
}
