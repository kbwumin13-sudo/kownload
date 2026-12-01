package http

import (
	"encoding/json"
	"reflect"
	"testing"

	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/GopeedLab/gopeed/pkg/protocol"
	fhttp "github.com/GopeedLab/gopeed/pkg/protocol/http"
)

func TestHTTPSegmentMapPreservesPrefetchAndRetiredRange(t *testing.T) {
	const mib int64 = 1 << 20
	f := buildFetcher()
	f.meta.Req = &base.Request{URL: "http://localhost/payload.bin"}
	f.meta.Opts = &base.Options{}
	f.meta.Res = &base.Resource{Size: 8 * mib, Range: true}
	f.resolveDataPos.Store(mib)
	victim := &connection{Role: rolePrimary, Chunk: &chunk{Begin: mib, End: 6*mib - 1, Downloaded: mib}, Downloaded: 2 * mib}
	helper := &connection{Role: roleWorker, Chunk: &chunk{Begin: 6 * mib, End: 8*mib - 1, Downloaded: 2 * mib}, Downloaded: 2 * mib,
		steal: &pendingSteal{victim: victim, begin: 4 * mib, end: 6*mib - 1}}
	// The connection order need not match the ranges' current positions.
	f.connections = []*connection{helper, victim}
	if !f.commitSteal(helper) {
		t.Fatal("fixture steal did not commit")
	}
	want := &protocol.SegmentMap{Length: 8 * mib, Segments: []protocol.StatsSegment{
		{Start: 0, End: mib, Downloaded: mib},
		{Start: mib, End: 4 * mib, Downloaded: mib},
		{Start: 4 * mib, End: 6 * mib, Downloaded: 0},
		{Start: 6 * mib, End: 8 * mib, Downloaded: 2 * mib},
	}}
	assertMap := func(f *Fetcher) {
		t.Helper()
		encoded, err := json.Marshal(f.Stats())
		if err != nil {
			t.Fatal(err)
		}
		var stats struct {
			Map *protocol.SegmentMap `json:"segmentMap"`
		}
		if err := json.Unmarshal(encoded, &stats); err != nil || !reflect.DeepEqual(stats.Map, want) {
			t.Fatalf("segment map = %+v, want %+v (%v)", stats.Map, want, err)
		}
	}
	assertMap(f)
	fm := &FetcherManager{}
	checkpoint, err := fm.Store(f)
	if err != nil {
		t.Fatal(err)
	}
	template, restore := fm.Restore()
	encoded, err := json.Marshal(checkpoint)
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(encoded, template); err != nil {
		t.Fatal(err)
	}
	assertMap(restore(f.Meta(), template).(*Fetcher))
	// An incomplete byte accounting cannot justify painting the gap.
	helper.Downloaded--
	if got := f.Stats().(*fhttp.Stats).SegmentMap; got != nil {
		t.Fatalf("a range with unaccounted bytes produced a segment map: %+v", got)
	}
}

func TestHTTPSegmentMapSequentialAndUnknownLength(t *testing.T) {
	f := buildFetcher()
	f.meta.Res = &base.Resource{Size: 100}
	f.connections = []*connection{{Chunk: &chunk{Downloaded: 40}, Downloaded: 40}}
	want := &protocol.SegmentMap{Length: 100, Segments: []protocol.StatsSegment{{End: 100, Downloaded: 40}}}
	if got := f.Stats().(*fhttp.Stats).SegmentMap; !reflect.DeepEqual(got, want) {
		t.Fatalf("sequential map = %+v, want %+v", got, want)
	}
	f.meta.Res.Size = 0
	if got := f.Stats().(*fhttp.Stats).SegmentMap; got != nil {
		t.Fatalf("unknown size produced a segment map: %+v", got)
	}
}
