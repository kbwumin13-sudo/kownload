package bt

import (
	"context"
	"fmt"
	"slices"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/bt"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
)

func TestPublicTrackerSelection(t *testing.T) {
	origins := [][]string{{"https://t.invalid:443/announce"}, {"https://other.invalid/announce"}}
	for _, u := range []string{"http://a.invalid/announce", "udp://a.invalid:80/announce", "https://a.invalid/token/announce", "https://a.invalid/announce?key=secret", "https://a.invalid/announce#key", "https://token@a.invalid/announce", "https://a.invalid:120/announce", "https://a.invalid/%61nnounce"} {
		if standardHTTPS([]string{u}) {
			t.Fatalf("selected %q", u)
		}
	}
	var subs [][]string
	for i := range 60 {
		subs = append(subs, []string{fmt.Sprintf("udp://t%d.invalid:80/announce", i)})
	}
	for i := range 40 {
		subs = append(subs, []string{fmt.Sprintf("https://t%d.invalid/announce", i)})
	}
	if len(publicTrackerChoices(subs)) != 32 || len(publicTrackerChoices(origins)) != 2 {
		t.Fatal("wrong public window")
	}
	mixed := slices.Clone(subs)
	mixed[27], mixed[60] = mixed[60], mixed[27]
	if !slices.EqualFunc(mixTrackerTransports(mixed), mixed, slices.Equal[[]string]) {
		t.Fatal("reordered a healthy mixed window")
	}
	got := mixTrackerTransports(subs)
	if len(got) != len(subs) {
		t.Fatal("changed tracker count")
	}
	for i := range 14 {
		if got[i*2][0] != subs[60+i][0] || got[i*2+1][0] != subs[i][0] {
			t.Fatalf("first wave %d", i)
		}
	}
	if !slices.EqualFunc(got[28:], append(slices.Clone(subs[14:60]), subs[74:]...), slices.Equal[[]string]) {
		t.Fatal("changed remaining tiers")
	}
}

func TestPublicTrackerConfirmationScope(t *testing.T) {
	offlineClient(t)
	yes := true
	info := metainfo.Info{Name: "private.bin", Length: 100, PieceLength: 16384, Pieces: make([]byte, 20), Private: &yes}
	raw, err := bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	mi := &metainfo.MetaInfo{InfoBytes: raw, Announce: "http://127.0.0.1:1/announce"}
	uri := mi.Magnet(nil, nil).String()
	f := buildFetcher().(*Fetcher)
	defer f.Close()
	const extra = "https://example.invalid/announce"
	f.config.Trackers = []string{extra, extra, "https://other.invalid/announce?token=secret"}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	done := make(chan error, 1)
	out := t.TempDir()
	go func() { done <- f.ResolveTask(ctx, &base.Request{URL: uri}, &base.Options{Path: out}) }()
	tr := waitTorrentRefs(t, 1)
	trackers := func() []string { m := tr.Metainfo(); return m.UpvertedAnnounceList().DistinctValues() }
	if s := f.Stats().(*model.Stats); s.PublicSearch || s.PublicTrackerCount != 1 || len(trackers()) != 1 {
		t.Fatal("subscriptions announced without consent", trackers())
	}
	f.discoveryQueued.Store(true)
	if f.TryPublicTrackers() == nil {
		t.Fatal("bypassed queue")
	}
	f.discoveryQueued.Store(false)
	if err := f.TryPublicTrackers(); err != nil {
		t.Fatal(err)
	}
	if !slices.Contains(trackers(), extra) || len(trackers()) != 2 || f.TryPublicTrackers() == nil || !f.Stats().(*model.Stats).PublicSearch {
		t.Fatal("wrong expansion", trackers())
	}
	if err = f.SupplyMetadata(localFile(t, mi)); err != nil {
		t.Fatal(err)
	}
	if err = <-done; err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(trackers(), []string{mi.Announce}) || f.Meta().Req.URL != uri || f.TryPublicTrackers() == nil {
		t.Fatal("private scope not restored", trackers())
	}
}
