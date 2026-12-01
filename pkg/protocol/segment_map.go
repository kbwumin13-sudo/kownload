package protocol

// MaxStatsSegments bounds the size of a segment map returned by polling stats.
const MaxStatsSegments = 512

// SegmentMap reports positions along one resource axis. The protocol defines
// the unit, and the ordered segments can have gaps but may not overlap.
type SegmentMap struct {
	Length   int64          `json:"length"`
	Segments []StatsSegment `json:"segments"`
}

// StatsSegment covers [Start, End). Downloaded is the length of the contiguous
// downloaded prefix beginning at Start, in the same unit as the endpoints.
type StatsSegment struct {
	Start      int64 `json:"start"`
	End        int64 `json:"end"`
	Downloaded int64 `json:"downloaded"`
}
