package http

import (
	"cmp"
	"slices"

	"github.com/GopeedLab/gopeed/pkg/protocol"
)

// segmentMapLocked snapshots the range assignments and committed byte counts.
// The caller holds connMu so a split or handoff cannot change either halfway.
func (f *Fetcher) segmentMapLocked() *protocol.SegmentMap {
	if f.meta == nil || f.meta.Res == nil || f.meta.Res.Size <= 0 {
		return nil
	}
	length := f.meta.Res.Size
	if len(f.connections) == 0 {
		// Only the adopted prefix is in the output file. The live prefetch
		// buffer may still be discarded and does not count here.
		prefix := f.resolveDataPos.Load()
		if prefix <= 0 || prefix > length {
			return nil
		}
		return &protocol.SegmentMap{Length: length, Segments: []protocol.StatsSegment{{End: length, Downloaded: prefix}}}
	}
	if !f.usesRanges() {
		// A sequential response has a placeholder chunk end. Its bytes are
		// written consecutively from offset zero, across a single stream.
		if len(f.connections) != 1 {
			return nil
		}
		conn := f.connections[0]
		if conn.Chunk == nil || conn.Chunk.Begin != 0 || conn.Downloaded != conn.Chunk.Downloaded || conn.Downloaded < 0 || conn.Downloaded > length {
			return nil
		}
		return &protocol.SegmentMap{Length: length, Segments: []protocol.StatsSegment{{End: length, Downloaded: conn.Downloaded}}}
	}
	if len(f.connections) > protocol.MaxStatsSegments {
		return nil
	}
	return f.rangeSegmentMapLocked(length)
}

func (f *Fetcher) rangeSegmentMapLocked(length int64) *protocol.SegmentMap {
	var counted int64
	ranges := make([]protocol.StatsSegment, 0, len(f.connections))
	for _, conn := range f.connections {
		chunk := conn.Chunk
		if chunk == nil || chunk.Begin < 0 || chunk.End < chunk.Begin-1 || chunk.End >= length || conn.Downloaded < chunk.Downloaded || conn.Downloaded > length-counted {
			return nil
		}
		end := chunk.End + 1 // The fetcher uses inclusive ends.
		if chunk.Downloaded < 0 || chunk.Downloaded > end-chunk.Begin {
			return nil
		}
		counted += conn.Downloaded
		if end > chunk.Begin {
			ranges = append(ranges, protocol.StatsSegment{Start: chunk.Begin, End: end, Downloaded: chunk.Downloaded})
		}
	}
	if len(ranges) == 0 {
		return nil
	}
	slices.SortFunc(ranges, func(a, b protocol.StatsSegment) int { return cmp.Compare(a.Start, b.Start) })

	// Streams initially own the whole file after the prefetched prefix. A
	// transfer of ownership preserves coverage, and a stream only replaces
	// its current assignment after finishing it. The spaces between current
	// assignments can therefore only be the adopted prefix or retired,
	// completed assignments. Require their lengths to match the bytes counted
	// outside the current assignments, including for restored checkpoints.
	var cursor, gaps, present int64
	segments := make([]protocol.StatsSegment, 0, len(ranges)+1)
	for _, segment := range ranges {
		if segment.Start < cursor {
			return nil
		}
		if gap := segment.Start - cursor; gap > 0 {
			segments = append(segments, protocol.StatsSegment{Start: cursor, End: segment.Start, Downloaded: gap})
			gaps += gap
		}
		segments = append(segments, segment)
		cursor = segment.End
		present += segment.Downloaded
	}
	if gap := length - cursor; gap > 0 {
		segments = append(segments, protocol.StatsSegment{Start: cursor, End: length, Downloaded: gap})
		gaps += gap
	}
	if counted-present != gaps || len(segments) > protocol.MaxStatsSegments {
		return nil
	}
	return &protocol.SegmentMap{Length: length, Segments: segments}
}
