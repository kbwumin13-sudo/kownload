package netdisk

import (
	"context"
	"fmt"
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
	"time"
)

type Session struct {
	ID                  string
	Capture             model.Capture
	CreatedAt           time.Time
	chosenInBrowser     bool
	AccountConnectionID string
	AuthRevision        int64
	IdentityVerified    bool
	AllowAutoTransfer   bool
}

type VerifiedAccount struct {
	AccountID        string
	IdentityVerified bool
	DisplayName      string
	SupportsPersist  bool
}

// AccountVerifier is optionally implemented by providers that can verify a
// captured credential bundle online and report whether it may be persisted.
type AccountVerifier interface {
	VerifyAccount(ctx context.Context, client *APIClient, ss *Session) (*VerifiedAccount, error)
}

// TransferReconciler is optionally implemented by providers that can query
// recorded async transfer operations read-only after an interruption.
type TransferReconciler interface {
	ReconcileTransfer(ctx context.Context, client *APIClient, ss *Session, receipt *model.TransferReceipt) (*model.TransferReceipt, error)
}

type transferProgressKey struct{}

// TransferProgressEvent reports durable remote side effects as soon as the
// provider receives a folder ID, async task ID, or confirmed copy ID.
type TransferProgressEvent struct {
	FolderID     string
	PendingFile  string
	PendingTask  string
	ClearPending string
	Receipt      *model.TransferReceipt
}

type TransferProgressFunc func(TransferProgressEvent) error

func withTransferProgress(ctx context.Context, fn TransferProgressFunc) context.Context {
	if fn == nil {
		return ctx
	}
	return context.WithValue(ctx, transferProgressKey{}, fn)
}

func emitTransferProgress(ctx context.Context, ev TransferProgressEvent) error {
	if fn, ok := ctx.Value(transferProgressKey{}).(TransferProgressFunc); ok && fn != nil {
		return fn(ev)
	}
	return nil
}

type Download struct {
	URL       string
	Header    map[string]string
	Cookies   []model.Cookie
	ExpiresAt time.Time
	File      model.File
}

type Provider interface {
	Info() model.ProviderInfo
	List(context.Context, *APIClient, *Session, model.Source, string) (*model.Listing, error)
	Resolve(context.Context, *APIClient, *Session, model.Source, model.File) (*Download, error)
	Transfer(context.Context, *APIClient, *Session, model.Source, []model.File, string) (*model.TransferReceipt, error)
	Cleanup(context.Context, *APIClient, *Session, *model.TransferReceipt) error
}

type Error struct {
	Code    string
	Message string
	// cause is a typed condition callers may act on, such as a deferral.
	cause error
}

func (e *Error) Error() string        { return e.Message }
func (e *Error) Unwrap() error        { return e.cause }
func Fail(code, message string) error { return &Error{Code: code, Message: message} }
func LoginRequired(name string) error {
	return Fail("login_required", fmt.Sprintf("请在浏览器登录%s，再同步登录状态", name))
}
func TransferRequired() error { return Fail("transfer_required", "此分享需要先转存到网盘") }
