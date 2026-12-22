package bt

import "github.com/GopeedLab/gopeed/pkg/protocol"

type ReqExtra struct {
	Trackers []string `json:"trackers"`
}

type TrackerAnnounces struct {
	Succeeded   int    `json:"succeeded"`
	Failed      int    `json:"failed"`
	LastFailure string `json:"lastFailure,omitempty"`
}

// Counts individual outbound transport attempts (including protocol retries).
type PeerAttempts struct {
	DialFailed           int    `json:"dialFailed"`
	LastDialFailure      string `json:"lastDialFailure,omitempty"`
	HandshakeFailed      int    `json:"handshakeFailed"`
	LastHandshakeFailure string `json:"lastHandshakeFailure,omitempty"`
	Limited              bool   `json:"limited,omitempty"`
}

// Stats for torrent
type Stats struct {
	DHTReplies         *int   `json:"dhtReplies,omitempty"`
	DHTCandidates      *int   `json:"dhtCandidates,omitempty"`
	PublicTrackerCount int    `json:"publicTrackerCount,omitempty"`
	PublicSearch       bool   `json:"publicSearch,omitempty"`
	ExtraDHTLookups    int    `json:"extraDhtLookups,omitempty"`
	RecentPeers        *int   `json:"recentPeers,omitempty"`
	LastPayloadSeconds *int64 `json:"lastPayloadSeconds,omitempty"`
	RedundantBytes     *int64 `json:"redundantBytes,omitempty"`
	UncoveredPieces    *int   `json:"uncoveredPieces,omitempty"`
	TrackerPeers       *int   `json:"trackerPeers,omitempty"`
	DHTPeers           *int   `json:"dhtPeers,omitempty"`
	PEXPeers           *int   `json:"pexPeers,omitempty"`
	RetryingSource     bool   `json:"retryingSource,omitempty"`

	// Counters cover the current native session. Absent before acquisition.
	UsefulBytes     *int64 `json:"usefulBytes,omitempty"`
	WastedChunks    *int64 `json:"wastedChunks,omitempty"`
	DiscoveryQueued bool   `json:"discoveryQueued,omitempty"`
	IdlePayload     bool   `json:"idlePayload,omitempty"`
	WaitingForSlot  bool   `json:"waitingForSlot,omitempty"`
	// health indicators of torrents, from large to small, ConnectedSeeders are also the key to the health of seed resources
	TotalPeers       int               `json:"totalPeers"`
	ActivePeers      int               `json:"activePeers"`
	ConnectedSeeders int               `json:"connectedSeeders"`
	PendingPeers     int               `json:"pendingPeers"`
	ConnectingPeers  int               `json:"connectingPeers"`
	TrackerAnnounces *TrackerAnnounces `json:"trackerAnnounces,omitempty"`
	PeerAttempts     *PeerAttempts     `json:"peerAttempts,omitempty"`
	MetadataReady    bool              `json:"metadataReady"`
	// Piece counts are absent until this session has loaded the metadata.
	TotalPieces     *int `json:"totalPieces,omitempty"`
	VerifiedPieces  *int `json:"verifiedPieces,omitempty"`
	AvailablePieces *int `json:"availablePieces,omitempty"`
	// SegmentMap uses piece indices across the entire torrent.
	SegmentMap *protocol.SegmentMap `json:"segmentMap,omitempty"`
	// Total seed bytes
	SeedBytes int64 `json:"seedBytes"`
	// Seed ratio
	SeedRatio float64 `json:"seedRatio"`
	// Total seed time
	SeedTime int64 `json:"seedTime"`
}
