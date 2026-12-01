package bt

import (
	"github.com/GopeedLab/gopeed/pkg/protocol"
	"github.com/anacrolix/torrent"
)

// PieceStateRuns visits every piece under the torrent client's read lock and
// allocates one run per state change. Bound that cost on the stats polling path.
const maxSegmentMapPieces = 32 * 1024

func torrentSegmentMap(native *torrent.Torrent, total, verified int) *protocol.SegmentMap {
	if total <= 0 {
		return nil
	}
	if verified == 0 || verified == total {
		return &protocol.SegmentMap{Length: int64(total), Segments: []protocol.StatsSegment{{End: int64(total), Downloaded: int64(verified)}}}
	}
	if total > maxSegmentMapPieces {
		return nil
	}
	return pieceRunSegmentMap(int64(total), native.PieceStateRuns())
}

// Report only verified pieces. The kernel can report partial pieces but their
// downloaded blocks do not necessarily form a prefix of a piece.
func pieceRunSegmentMap(length int64, runs torrent.PieceStateRuns) *protocol.SegmentMap {
	var start int64
	var segments []protocol.StatsSegment
	for _, run := range runs {
		end := start + int64(run.Length)
		if run.Ok && run.Complete {
			last := len(segments) - 1
			if last >= 0 && segments[last].End == start {
				segments[last].End = end
				segments[last].Downloaded += int64(run.Length)
			} else {
				if len(segments) == protocol.MaxStatsSegments {
					return nil
				}
				segments = append(segments, protocol.StatsSegment{Start: start, End: end, Downloaded: int64(run.Length)})
			}
		}
		start = end
	}
	if len(segments) == 0 {
		segments = []protocol.StatsSegment{{End: length}}
	}
	return &protocol.SegmentMap{Length: length, Segments: segments}
}
