package netdisk

import "time"

// Source identifies a cloud drive page without a resolved, expiring download URL.
type Source struct {
	Provider string `json:"provider"`
	URL      string `json:"url"`
	ShareID  string `json:"shareId,omitempty"`
	Password string `json:"password,omitempty"`
	ParentID string `json:"parentId,omitempty"`
}

type File struct {
	ID    string            `json:"id"`
	Name  string            `json:"name"`
	Path  string            `json:"path,omitempty"`
	Size  int64             `json:"size"`
	Hash  string            `json:"hash,omitempty"`
	IsDir bool              `json:"isDir"`
	Meta  map[string]string `json:"meta,omitempty"`
}

type Cookie struct {
	Name    string  `json:"name"`
	Value   string  `json:"value"`
	Domain  string  `json:"domain"`
	Path    string  `json:"path"`
	Secure  bool    `json:"secure"`
	Expires float64 `json:"expires,omitempty"`
}

// Capture is accepted only through the authenticated local browser bridge.
// It is kept in memory, never in task snapshots or protocol state.
type Capture struct {
	Provider   string            `json:"provider"`
	SourcePage string            `json:"sourcePage"`
	Browser    string            `json:"browser"`
	InstanceID string            `json:"instanceId"`
	ContextID  string            `json:"contextId"`
	AccountID  string            `json:"accountId,omitempty"`
	Cookies    []Cookie          `json:"cookies,omitempty"`
	Headers    map[string]string `json:"headers,omitempty"`
	Tokens     map[string]string `json:"tokens,omitempty"`
	Share      map[string]string `json:"share,omitempty"`
	Files      []File            `json:"files,omitempty"`
}

type ReqExtra struct {
	Provider            string `json:"provider"`
	Source              Source `json:"source"`
	File                File   `json:"file"`
	SessionID           string `json:"sessionId,omitempty"`
	AccountID           string `json:"accountId,omitempty"`
	AccountConnectionID string `json:"accountConnectionId,omitempty"`
	AuthRevision        int64  `json:"authRevision,omitempty"`
	BatchID             string `json:"batchId,omitempty"`
	OperationID         string `json:"operationId,omitempty"`
	// Deferred binds a share task to its durable batch manifest.
	Deferred bool `json:"deferred,omitempty"`
}

type Listing struct {
	TransferDefault     *bool  `json:"transferDefault,omitempty"`
	OwnedShare          bool   `json:"ownedShare,omitempty"`
	Source              Source `json:"source"`
	SessionID           string `json:"sessionId,omitempty"`
	Files               []File `json:"files"`
	NextPage            string `json:"nextPage,omitempty"`
	Title               string `json:"title,omitempty"`
	AccountConnectionID string `json:"accountConnectionId,omitempty"`
	AccountDisplayName  string `json:"accountDisplayName,omitempty"`
	AccountStatus       string `json:"accountStatus,omitempty"`
	AccountRemembered   bool   `json:"accountRemembered,omitempty"`
	AllowAutoTransfer   bool   `json:"allowAutoTransfer,omitempty"`
}

type ProviderCapabilities struct {
	PersonalList       bool   `json:"personalList,omitempty"`
	ShareList          bool   `json:"shareList,omitempty"`
	GuestList          bool   `json:"guestList,omitempty"`
	PersistentAccount  bool   `json:"persistentAccount,omitempty"`
	CredentialRotation bool   `json:"credentialRotation,omitempty"`
	AutoTransfer       bool   `json:"autoTransfer,omitempty"`
	TransferReconcile  bool   `json:"transferReconcile,omitempty"`
	SafeCleanup        bool   `json:"safeCleanup,omitempty"`
	ContentDigest      string `json:"contentDigest,omitempty"`
	VerifiedTier       string `json:"verifiedTier,omitempty"`
}

type ProviderInfo struct {
	ID           string                `json:"id"`
	Name         string                `json:"name"`
	Hosts        []string              `json:"hosts"`
	APIHosts     []string              `json:"apiHosts"`
	Capabilities *ProviderCapabilities `json:"capabilities,omitempty"`
}

// AccountConnection stores durable, non-secret metadata for a remembered cloud
// drive account. Reusable credentials are stored separately in the platform
// secret store under SecretRef and never written to ordinary database state.
type AccountConnection struct {
	TransferDefault   bool      `json:"transferDefault,omitempty"`
	Version           int       `json:"version"`
	ID                string    `json:"id"`
	Provider          string    `json:"provider"`
	AccountID         string    `json:"accountId,omitempty"`
	IdentityVerified  bool      `json:"identityVerified,omitempty"`
	DisplayName       string    `json:"displayName,omitempty"`
	AuthMode          string    `json:"authMode"`
	AuthRevision      int64     `json:"authRevision"`
	PreferredBrowser  string    `json:"preferredBrowser,omitempty"`
	IsDefault         bool      `json:"isDefault,omitempty"`
	AllowAutoTransfer bool      `json:"allowAutoTransfer,omitempty"`
	SecretRef         string    `json:"secretRef,omitempty"`
	Status            string    `json:"status"`
	LastError         string    `json:"lastError,omitempty"`
	VerifiedAt        time.Time `json:"verifiedAt,omitempty"`
	CreatedAt         time.Time `json:"createdAt"`
	UpdatedAt         time.Time `json:"updatedAt"`
}

type BrowserRequest struct {
	ID                  string    `json:"id"`
	Source              Source    `json:"source"`
	InstanceID          string    `json:"instanceId,omitempty"`
	ExpiresAt           time.Time `json:"expiresAt"`
	State               string    `json:"state"`
	SessionID           string    `json:"sessionId,omitempty"`
	Message             string    `json:"message,omitempty"`
	RememberAccount     bool      `json:"rememberAccount,omitempty"`
	AllowAutoTransfer   bool      `json:"allowAutoTransfer,omitempty"`
	ReconnectAccountID  string    `json:"reconnectAccountId,omitempty"`
	AccountConnectionID string    `json:"accountConnectionId,omitempty"`
}

type TransferReceipt struct {
	Version             int               `json:"version,omitempty"`
	BatchID             string            `json:"batchId"`
	Provider            string            `json:"provider"`
	AccountID           string            `json:"accountId"`
	AccountConnectionID string            `json:"accountConnectionId,omitempty"`
	FolderID            string            `json:"folderId,omitempty"`
	CreatedIDs          []string          `json:"createdIds"`
	Files               []File            `json:"files"`
	Source              Source            `json:"source"`
	Remaining           []string          `json:"remaining"`
	PendingTasks        map[string]string `json:"pendingTasks,omitempty"`
	State               string            `json:"state"`
	Message             string            `json:"message,omitempty"`
	AccountingError     string            `json:"accountingError,omitempty"`
}

type PreparedOperation struct {
	Version             int       `json:"version"`
	OperationID         string    `json:"operationId"`
	IntentHash          string    `json:"intentHash"`
	BatchID             string    `json:"batchId"`
	Provider            string    `json:"provider"`
	Source              Source    `json:"source"`
	AccountConnectionID string    `json:"accountConnectionId,omitempty"`
	State               string    `json:"state"`
	CreatedAt           time.Time `json:"createdAt"`
}
