package ed2k

type Stats struct {
	KadReplies     int    `json:"kadReplies"`
	Protocol       string `json:"protocol"`
	ServersReady   int    `json:"serversReady"`
	ServersKnown   int    `json:"serversKnown"`
	LowID          bool   `json:"lowId"`
	KadLive        int    `json:"kadLive"`
	KadKnown       int    `json:"kadKnown"`
	KadSearches    int    `json:"kadSearches"`
	ServerSearches int    `json:"serverSearches"`
	ServerReplies  int    `json:"serverReplies"`
	ServerSources  int    `json:"serverSources"`
	KadSources     int    `json:"kadSources"`
	LinkSources    int    `json:"linkSources"`
	Dialing        int    `json:"dialing"`
	Queued         int    `json:"queued"`
	BestRank       int    `json:"bestRank"`
	Supplying      int    `json:"supplying"`
	State          string `json:"state"`
	Paused         bool   `json:"paused"`
	ActivePeers    int    `json:"activePeers"`
	TotalPeers     int    `json:"totalPeers"`
	DownloadRate   int    `json:"downloadRate"`
	Upload         int64  `json:"upload"`
	UploadRate     int    `json:"uploadRate"`
	TotalDone      int64  `json:"totalDone"`
	TotalReceived  int64  `json:"totalReceived"`
	TotalWanted    int64  `json:"totalWanted"`
}
