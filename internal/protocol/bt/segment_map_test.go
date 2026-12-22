package bt

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/protocol"
	btstats "github.com/GopeedLab/gopeed/pkg/protocol/bt"
	"github.com/anacrolix/torrent"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
	"github.com/anacrolix/torrent/storage"
)

func TestBTSegmentMapUsesVerifiedPiecePositions(t *testing.T) {
	const pieceLength = 16 << 10
	const name = "piece-map.bin"
	payload := bytes.Repeat([]byte{0x4d}, 6*pieceLength)
	source := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(source, payload, 0600); err != nil {
		t.Fatal(err)
	}
	info := metainfo.Info{PieceLength: pieceLength}
	if err := info.BuildFromFilePath(source); err != nil {
		t.Fatal(err)
	}
	infoBytes, err := bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	mi := &metainfo.MetaInfo{InfoBytes: infoBytes}
	magnet, err := mi.MagnetV2()
	if err != nil {
		t.Fatal(err)
	}

	// Only pieces 1, 3, and 4 contain the torrent payload. The other pieces
	// occupy the same bytes on disk but fail hash verification.
	dir := t.TempDir()
	local := make([]byte, len(payload))
	copy(local[pieceLength:2*pieceLength], payload[pieceLength:2*pieceLength])
	copy(local[3*pieceLength:5*pieceLength], payload[3*pieceLength:5*pieceLength])
	if err := os.WriteFile(filepath.Join(dir, name), local, 0600); err != nil {
		t.Fatal(err)
	}
	cfg := torrent.NewDefaultClientConfig()
	LoopbackConfig(cfg, dir)
	client, err := torrent.NewClient(cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	native, err := client.AddMagnet(magnet.String())
	if err != nil {
		t.Fatal(err)
	}
	defer native.Drop()
	f := buildFetcher().(*Fetcher)
	f.heldTorrent = native
	if stats := f.Stats().(*btstats.Stats); stats.MetadataReady || stats.SegmentMap != nil {
		t.Fatalf("torrent without metadata exposed coordinates: %+v", stats)
	}
	if err := native.SetInfoBytes(infoBytes); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := native.VerifyDataContext(ctx); err != nil {
		t.Fatal(err)
	}
	native.DownloadAll()
	if got := native.PayloadActivity(); got.Uncovered != 3 || got.Available != 0 || !got.LastPayload.IsZero() {
		t.Fatalf("pending piece coverage: %+v", got)
	}
	stats := f.Stats().(*btstats.Stats)
	if stats.RecentPeers == nil || *stats.RecentPeers != 0 || stats.LastPayloadSeconds != nil || stats.UncoveredPieces != nil {
		t.Fatalf("unexpected attribution without an exclusive task: %+v", stats)
	}
	want := &protocol.SegmentMap{Length: 6, Segments: []protocol.StatsSegment{
		{Start: 1, End: 2, Downloaded: 1},
		{Start: 3, End: 5, Downloaded: 2},
	}}
	if got := stats.SegmentMap; !reflect.DeepEqual(got, want) {
		t.Fatalf("verified piece map = %+v, want %+v", got, want)
	}
	if stats.VerifiedPieces == nil || *stats.VerifiedPieces != 3 {
		t.Fatalf("verified count does not match the mapped pieces: %+v", stats)
	}
}

func TestBTSegmentMapBoundsFragmentedTorrents(t *testing.T) {
	const length = 2 * (protocol.MaxStatsSegments + 1)
	runs := make(torrent.PieceStateRuns, length)
	for i := range runs {
		runs[i].Length = 1
		runs[i].Completion = storage.Completion{Ok: true, Complete: i%2 == 0}
	}
	if got := pieceRunSegmentMap(length, runs); got != nil {
		t.Fatalf("overly fragmented torrent exposed %d segments", len(got.Segments))
	}
	const bigTorrent = maxSegmentMapPieces + 1
	if got := torrentSegmentMap(nil, bigTorrent, 1); got != nil {
		t.Fatal("large mixed torrent should use aggregate progress")
	}
	for _, verified := range []int{0, bigTorrent} {
		got := torrentSegmentMap(nil, bigTorrent, verified)
		want := &protocol.SegmentMap{Length: bigTorrent, Segments: []protocol.StatsSegment{{End: bigTorrent, Downloaded: int64(verified)}}}
		if !reflect.DeepEqual(got, want) {
			t.Fatalf("large torrent map = %+v, want %+v", got, want)
		}
	}
}
