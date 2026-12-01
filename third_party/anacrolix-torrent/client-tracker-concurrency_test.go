package torrent

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/anacrolix/torrent/metainfo"
)

func TestRegularTrackerAnnounceLimitAndCoverage(t *testing.T) {
	const count = 543
	cfg := TestingConfig(t)
	cfg.DisableTrackers = false
	cl, err := NewClient(cfg)
	if err != nil {
		t.Fatal(err)
	}
	arrived := make(chan int, count*2)
	release := make(chan struct{})
	var once sync.Once
	allow := func() { once.Do(func() { close(release) }) }
	var live, peak atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("event") != "started" {
			http.Error(w, "unavailable", 503)
			return
		}
		n := live.Add(1)
		defer live.Add(-1)
		for prev := peak.Load(); n > prev && !peak.CompareAndSwap(prev, n); prev = peak.Load() {
		}
		id, _ := strconv.Atoi(r.URL.Path[1:])
		arrived <- id
		select {
		case <-release:
		case <-r.Context().Done():
			return
		}
		http.Error(w, "unavailable", 503)
	}))
	defer server.Close()
	defer cl.Close()
	defer allow()
	deadline := time.After(10 * time.Second)
	seen := make(map[int]bool)
	tor, _ := cl.AddTorrentInfoHash(metainfo.Hash{1})
	urls := make([]string, count)
	for i := range urls {
		urls[i] = fmt.Sprintf("%s/%d", server.URL, i)
	}
	tor.AddTrackers([][]string{urls})
	next := func() {
		t.Helper()
		select {
		case id := <-arrived:
			if seen[id] {
				t.Fatalf("duplicate started request for %d", id)
			}
			seen[id] = true
		case <-deadline:
			t.Fatalf("only %d distinct trackers", len(seen))
		}
	}
	for range maxConcurrentRegularAnnounces - reservedFirstAnnounces {
		next()
	}
	select {
	case id := <-arrived:
		t.Fatalf("exceeded cap with tracker %d", id)
	case <-time.After(50 * time.Millisecond):
	}
	allow()
	for len(seen) < count {
		next()
	}
	if peak.Load() != maxConcurrentRegularAnnounces-reservedFirstAnnounces {
		t.Fatalf("peak=%d", peak.Load())
	}
}

func TestRegularTrackerDropCancelsInFlightAndQueuedStarts(t *testing.T) {
	cfg := TestingConfig(t)
	cfg.DisableTrackers = false
	cl, err := NewClient(cfg)
	if err != nil {
		t.Fatal(err)
	}
	requests := make(chan string, 128)
	var live atomic.Int32
	release := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		live.Add(1)
		defer live.Add(-1)
		requests <- r.URL.Query().Get("event")
		select {
		case <-r.Context().Done():
		case <-release:
		}
	}))
	defer server.Close()
	defer cl.Close()
	defer close(release)
	tor, _ := cl.AddTorrentInfoHash(metainfo.Hash{2})
	urls := make([]string, maxConcurrentRegularAnnounces*2)
	for i := range urls {
		urls[i] = fmt.Sprintf("%s/%d", server.URL, i)
	}
	tor.AddTrackers([][]string{urls})
	for range maxConcurrentRegularAnnounces - reservedFirstAnnounces {
		select {
		case ev := <-requests:
			if ev != "started" {
				t.Fatalf("event=%q", ev)
			}
		case <-time.After(3 * time.Second):
			t.Fatal("did not fill tracker window")
		}
	}
	tor.Drop()
	deadline := time.Now().Add(2 * time.Second)
	for live.Load() != 0 && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	if live.Load() != 0 {
		t.Fatalf("drop left %d active HTTP trackers", live.Load())
	}
	select {
	case ev := <-requests:
		t.Fatalf("queued tracker announced after drop, event=%q", ev)
	case <-time.After(100 * time.Millisecond):
	}
	cl.lock()
	active, rows := cl.regularTrackerAnnounceDispatcher.activeAnnounces, cl.regularTrackerAnnounceDispatcher.announceData.Len()
	cl.unlock()
	if active != 0 || rows != 0 {
		t.Fatalf("drop left active=%d scheduler_rows=%d", active, rows)
	}
}

// Dropping while a regular announce is waiting for its response must still notify
// a tracker that has previously acknowledged Started.
func TestRegularTrackerCloseDuringPeriodicAnnounceStillStops(t *testing.T) {
	cfg := TestingConfig(t)
	cfg.DisableTrackers = false
	cl, err := NewClient(cfg)
	if err != nil {
		t.Fatal(err)
	}
	requests := make(chan string, 8)
	release := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ev := r.URL.Query().Get("event")
		requests <- ev
		if ev == "" {
			select {
			case <-r.Context().Done():
			case <-release:
			}
			return
		}
		fmt.Fprint(w, "d8:intervali1800e5:peers0:e")
	}))
	defer srv.Close()
	defer cl.Close()
	defer close(release)
	tor, _ := cl.AddTorrentInfoHash(metainfo.Hash{18})
	tor.AddTrackers([][]string{{srv.URL}})
	expect := func(want string) {
		t.Helper()
		select {
		case got := <-requests:
			if got != want {
				t.Fatalf("want %q, got %q", want, got)
			}
		case <-time.After(2 * time.Second):
			t.Fatalf("missing %q", want)
		}
	}
	expect("started")
	d := &cl.regularTrackerAnnounceDispatcher
	for deadline := time.Now().Add(2 * time.Second); ; {
		cl.lock()
		ready := false
		for key, state := range tor.regularTrackerAnnounceState {
			if !state.lastOk.Completed.IsZero() {
				d.updateAnnounceState(key, func(s *announceState) { s.lastOk.Completed = time.Now().Add(-2 * time.Hour) })
				d.updateTimer()
				ready = true
			}
		}
		cl.unlock()
		if ready {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("tracker never acknowledged started")
		}
		time.Sleep(time.Millisecond)
	}
	expect("")
	tor.Drop()
	expect("stopped")
}
