package netdisk

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/GopeedLab/gopeed/internal/controller"
	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/internal/transfer"
	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
	"net/url"
	"path"
	"strings"
	"sync"
	"time"
)

type pending struct {
	Request           model.BrowserRequest
	Nonce             string
	ContextID         string
	CaptureStartedAt  time.Time
	reconnectRevision int64
	capturingSession  string
}

const captureFailureMessage = "网盘页面同步失败，请重新同步"

// Called with Service.mu held. Terminal states never become claimable again.
func (p *pending) update(now time.Time) {
	if p.Request.State != "waiting" && p.Request.State != "capturing" {
		return
	}
	if p.Request.State == "capturing" && !p.CaptureStartedAt.IsZero() && !now.Before(p.CaptureStartedAt.Add(60*time.Second)) {
		p.Request.State = "failed"
		p.Request.Message = captureFailureMessage
	} else if !now.Before(p.Request.ExpiresAt) {
		p.Request.State = "expired"
		p.Request.Message = "页面同步已超时，请重试"
	}
}

func (p *pending) ownsCapture(nonce string, c model.Capture) bool {
	return p != nil && nonce != "" && p.Nonce == nonce && c.InstanceID != "" && p.Request.InstanceID == c.InstanceID && c.ContextID != "" && p.ContextID == c.ContextID
}

type storedOperation struct {
	Operation model.PreparedOperation `json:"operation"`
	Prepared  Prepared                `json:"prepared"`
}

// CleanupError indicates that the local download and batch accounting succeeded,
// while removing the remote temporary transfer copy failed and remains retryable.
type CleanupError struct {
	Err error
}

func (e *CleanupError) Error() string {
	if e == nil || e.Err == nil {
		return "下载完成，临时副本待清理"
	}
	return "下载完成，临时副本待清理：" + e.Err.Error()
}

func (e *CleanupError) Unwrap() error { return e.Err }

type Service struct {
	mu             sync.Mutex
	providers      map[string]Provider
	sessions       map[string]*Session
	requests       map[string]*pending
	transfers      map[string]*model.TransferReceipt
	batches        map[string]*deferredBatch
	accounts       map[string]*model.AccountConnection
	operations     map[string]*storedOperation
	credCache      map[string]*storedCredentials
	accountFlights map[string]*accountFlight
	batchLocks     map[string]chan struct{}
	downloads      map[string]*Download
	state          fetcher.ProtocolStateStore
	secrets        SecretStore
	datasetID      string
}

func NewService(providers ...Provider) *Service {
	if len(providers) == 0 {
		providers = BuiltinProviders()
	}
	s := &Service{
		providers:      map[string]Provider{},
		sessions:       map[string]*Session{},
		requests:       map[string]*pending{},
		transfers:      map[string]*model.TransferReceipt{},
		batches:        map[string]*deferredBatch{},
		accounts:       map[string]*model.AccountConnection{},
		operations:     map[string]*storedOperation{},
		credCache:      map[string]*storedCredentials{},
		accountFlights: map[string]*accountFlight{},
		batchLocks:     map[string]chan struct{}{},
		downloads:      map[string]*Download{},
	}
	for _, p := range providers {
		s.providers[p.Info().ID] = p
	}
	return s
}
func randomID() string {
	b := make([]byte, 24)
	if _, e := rand.Read(b); e != nil {
		panic(e)
	}
	return hex.EncodeToString(b)
}
func clone[T any](v T) T { b, _ := json.Marshal(v); var c T; _ = json.Unmarshal(b, &c); return c }
func (s *Service) Infos() []model.ProviderInfo {
	ids := []string{"baidu", "aliyun", "mcloud", "tcloud", "xunlei", "quark", "uc", "123pan", "guangya"}
	out := []model.ProviderInfo{}
	for _, id := range ids {
		if p := s.providers[id]; p != nil {
			out = append(out, p.Info())
		}
	}
	return out
}
func (s *Service) Detect(raw string) (model.Source, error) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || u.User != nil || u.Scheme != "https" && u.Scheme != "http" {
		return model.Source{}, Fail("unsupported", "请输入有效的网盘分享链接")
	}
	for _, info := range s.Infos() {
		for _, h := range info.Hosts {
			if HostMatches(u.Hostname(), h) {
				q := u.Query()
				q.Del("gopeed_request")
				u.RawQuery = q.Encode()
				src := model.Source{Provider: info.ID, URL: u.String()}
				fragment, _ := url.Parse(u.EscapedFragment())
				parts := strings.Split(strings.Trim(u.Path, "/"), "/")
				for i, v := range parts {
					if (v == "s" || v == "share" || v == "t") && i+1 < len(parts) {
						src.ShareID = parts[i+1]
						break
					}
				}
				if info.ID == "baidu" && strings.Trim(u.Path, "/") == "share/init" {
					// surl omits the leading 1 used by the public /s/ link.
					src.ShareID = ""
					if v := q.Get("surl"); v != "" {
						src.ShareID = "1" + v
					}
				}
				if info.ID == "mcloud" && strings.Trim(u.Path, "/") == "shareweb" && fragment != nil {
					parts := strings.Split(strings.Trim(fragment.Path, "/"), "/")
					if len(parts) >= 3 && parts[0] == "w" && parts[1] == "i" {
						src.ShareID = parts[2]
					}
				}
				if src.ShareID == "" {
					for _, k := range []string{"shareId", "shareid", "linkID", "code"} {
						if v := u.Query().Get(k); v != "" {
							src.ShareID = v
							break
						}
					}
				}
				for _, k := range []string{"pwd", "password", "pass_code", "receive_code"} {
					if v := u.Query().Get(k); v != "" {
						src.Password = v
						break
					}
				}
				if src.Password == "" && strings.HasPrefix(u.EscapedFragment(), "pwd=") {
					fq, _ := url.ParseQuery(u.EscapedFragment())
					src.Password = fq.Get("pwd")
				}
				return src, nil
			}
		}
	}
	return model.Source{}, Fail("unsupported", "该链接不属于内置支持的九类网盘")
}
func (s *Service) ValidateSource(src model.Source) (model.Source, error) {
	detected, err := s.Detect(src.URL)
	if err != nil {
		return src, err
	}
	if src.Provider != "" && src.Provider != detected.Provider {
		return src, Fail("invalid_source", "网盘类型与来源页面不一致")
	}
	src.Provider = detected.Provider
	return src, nil
}

// normalizeInputSource resolves a fresh public input. Persisted task sources
// keep their original interpretation, including owned copies which deliberately
// use a share page URL with an empty ShareID.
func (s *Service) normalizeInputSource(src model.Source) (model.Source, error) {
	detected, err := s.Detect(src.URL)
	if err != nil {
		return src, err
	}
	if src.Provider != "" && src.Provider != detected.Provider {
		return src, Fail("invalid_source", "网盘类型与来源页面不一致")
	}
	if detected.ShareID != "" {
		if src.ShareID != "" && src.ShareID != detected.ShareID {
			return src, Fail("invalid_source", "分享标识与链接不一致")
		}
		src.ShareID = detected.ShareID
	} else if src.ShareID != "" {
		page, _ := url.Parse(detected.URL)
		if personalHomeURL(detected.Provider, page) {
			return src, Fail("invalid_source", "个人网盘地址与分享标识不一致")
		}
	}
	src.Provider, src.URL = detected.Provider, detected.URL
	if src.Password == "" {
		src.Password = detected.Password
	}
	return src, nil
}

func sameSource(a, b model.Source) bool {
	if a.Provider != b.Provider {
		return false
	}
	if a.ShareID != "" || b.ShareID != "" {
		return a.ShareID == b.ShareID
	}
	x, e1 := url.Parse(a.URL)
	y, e2 := url.Parse(b.URL)
	if e1 != nil || e2 != nil {
		return false
	}
	xHome, yHome := personalHomeURL(a.Provider, x), personalHomeURL(b.Provider, y)
	if x.Host != y.Host && !(a.Provider == "aliyun" && xHome && yHome) {
		return false
	}
	if xHome || yHome {
		return xHome && yHome
	}
	return x.Path == y.Path
}

// Only observed personal entry/home routes are equivalent; share identity is
// checked first, and unknown paths or hash routes keep their own identity.
func personalHomeURL(provider string, u *url.URL) bool {
	route := strings.SplitN(u.EscapedFragment(), "?", 2)[0]
	entry := (u.EscapedPath() == "" || u.EscapedPath() == "/") && route == ""
	switch provider {
	case "quark", "uc":
		host := "pan.quark.cn"
		if provider == "uc" {
			host = "drive.uc.cn"
		}
		return u.Host == host && (entry || u.EscapedPath() == "/list" && (route == "" || route == "/list/all"))
	case "mcloud":
		return (u.Host == "yun.139.com" || u.Host == "caiyun.139.com") && (entry || u.EscapedPath() == "/w/" && (route == "/index" || route == "/"))
	case "tcloud":
		return u.Host == "cloud.189.cn" && route == "" && (u.EscapedPath() == "/web/main/" || u.EscapedPath() == "/web/main" || u.EscapedPath() == "/web/main/file/folder/-11")
	case "aliyun":
		return (u.Host == "www.alipan.com" || u.Host == "alipan.com") && u.EscapedPath() == "/drive/file/all" && route == ""
	}
	return false
}

type BrowserRequestOptions struct {
	InstanceID         string
	RememberAccount    bool
	AllowAutoTransfer  bool
	ReconnectAccountID string
}

func (s *Service) RequestBrowser(src model.Source, instance string) (*model.BrowserRequest, error) {
	return s.RequestBrowserWithOptions(src, BrowserRequestOptions{InstanceID: instance})
}

func (s *Service) RequestBrowserWithOptions(src model.Source, opts BrowserRequestOptions) (*model.BrowserRequest, error) {
	src, err := s.normalizeInputSource(src)
	if err != nil {
		return nil, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	var reconnectRevision int64
	if opts.ReconnectAccountID != "" {
		existing := s.accounts[opts.ReconnectAccountID]
		if existing == nil || existing.Provider != src.Provider {
			return nil, Fail("not_found", "要重新连接的网盘账号不存在")
		}
		reconnectRevision = existing.AuthRevision
	}
	for id, p := range s.requests {
		if time.Now().After(p.Request.ExpiresAt) {
			delete(s.requests, id)
		}
	}
	if len(s.requests) >= 64 {
		return nil, Fail("busy", "待同步的网盘页面过多，请完成或取消已有请求")
	}
	r := model.BrowserRequest{
		ID:                 randomID(),
		Source:             src,
		InstanceID:         opts.InstanceID,
		State:              "waiting",
		ExpiresAt:          time.Now().Add(10 * time.Minute),
		RememberAccount:    opts.RememberAccount,
		AllowAutoTransfer:  opts.AllowAutoTransfer,
		ReconnectAccountID: opts.ReconnectAccountID,
	}
	s.requests[r.ID] = &pending{Request: r, reconnectRevision: reconnectRevision}
	c := clone(r)
	return &c, nil
}
func (s *Service) BrowserStatus(id string) (*model.BrowserRequest, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	p := s.requests[id]
	if p == nil {
		return nil, Fail("expired", "页面同步请求不存在或已取消")
	}
	p.update(time.Now())
	r := clone(p.Request)
	return &r, nil
}
func (s *Service) CancelBrowser(id string) { s.mu.Lock(); delete(s.requests, id); s.mu.Unlock() }

type ClaimResult struct {
	Request model.BrowserRequest `json:"request"`
	Nonce   string               `json:"nonce"`
}

func (s *Service) Claim(raw, instance, browser, contextID string, requestID ...string) (*ClaimResult, error) {
	src, err := s.Detect(raw)
	if err != nil {
		return nil, err
	}
	if instance == "" || contextID == "" {
		return nil, Fail("invalid_context", "无法确认浏览器窗口")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	for id, p := range s.requests {
		if len(requestID) > 0 && requestID[0] != "" {
			if requestID[0] != id {
				continue
			}
		} else if p.Request.InstanceID == "" {
			continue
		}
		p.update(time.Now())
		if (p.Request.State != "waiting" && p.Request.State != "capturing") || !sameSource(src, p.Request.Source) {
			continue
		}
		if p.Request.InstanceID != "" && p.Request.InstanceID != instance {
			continue
		}
		if p.ContextID != "" && p.ContextID != contextID {
			if !sameBrowserTab(p.ContextID, contextID) {
				continue
			}
			p.Nonce = randomID()
			p.capturingSession = ""
		}
		p.Request.InstanceID = instance
		p.ContextID = contextID
		p.Request.State = "capturing"
		if p.CaptureStartedAt.IsZero() {
			p.CaptureStartedAt = time.Now()
		}
		if p.Nonce == "" {
			p.Nonce = randomID()
		}
		return &ClaimResult{clone(p.Request), p.Nonce}, nil
	}
	return nil, nil
}

// A page reload may replace its document, but another tab cannot take ownership.
func sameBrowserTab(a, b string) bool {
	x, y := strings.Split(a, ":"), strings.Split(b, ":")
	return len(x) == 5 && len(y) == 5 && x[0] == y[0] && x[1] == y[1] && x[4] == y[4]
}

type CaptureResult struct {
	SessionID         string                   `json:"sessionId"`
	Source            model.Source             `json:"source"`
	Files             []model.File             `json:"files"`
	AccountConnection *model.AccountConnection `json:"accountConnection,omitempty"`
}

// Ownership is checked before payload validation, including CaptureContext's
// preflight. An invalid payload can fail only the request that sent it.
func (s *Service) capturePending(requestID, nonce string, c model.Capture) (*pending, error) {
	if requestID == "" {
		return nil, nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	p := s.requests[requestID]
	if p != nil {
		p.update(time.Now())
	}
	if !p.ownsCapture(nonce, c) || (p.Request.State != "capturing" && p.Request.State != "ready") {
		return nil, Fail("expired", "来源页面已变化，请重新同步")
	}
	return p, nil
}

func (s *Service) failCapture(requestID, nonce string, c model.Capture, owner *pending, stagedID string, err error) {
	if owner == nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	p := s.requests[requestID]
	if p != owner || !p.ownsCapture(nonce, c) || p.capturingSession != stagedID {
		return
	}
	p.update(time.Now())
	if p.Request.State == "capturing" {
		p.Request.State = "failed"
		p.Request.Message = captureFailureMessage
		if stagedID != "" {
			var accountErr *Error
			if errors.As(err, &accountErr) {
				p.Request.Message = accountErr.Error()
			}
		}
	}
}

// CaptureContext uses the official current-user response where a browser page
// does not expose a stable UID. Transient cookies cannot identify an account.
func (s *Service) CaptureContext(ctx context.Context, ctl *controller.Controller, requestID, nonce string, c model.Capture) (*CaptureResult, error) {
	return s.capture(ctx, ctl, requestID, nonce, c, true)
}

func quarkAccountID(ctx context.Context, client *APIClient, src model.Source) string {
	info, err := apiJSON(ctx, client, "GET", "https://pan.quark.cn/account/info", nil, requestHeaders(nil, src))
	if err != nil || !yes(info["success"]) {
		return ""
	}
	return quarkIdentityData(obj(info["data"]))
}
func quarkIdentityData(data object) string {
	if id := first(data, "ucid", "uid", "user_id", "userId"); id != "" {
		return id
	}
	return first(obj(at(data, "config", "cloudDriveConfig", "paramInfo")), "ucid")
}

func (s *Service) Capture(requestID, nonce string, c model.Capture) (*CaptureResult, error) {
	return s.capture(context.Background(), nil, requestID, nonce, c, false)
}

func (s *Service) capture(ctx context.Context, ctl *controller.Controller, requestID, nonce string, c model.Capture, online bool) (_ *CaptureResult, err error) {
	owner, err := s.capturePending(requestID, nonce, c)
	if err != nil {
		return nil, err
	}
	var stagedID string
	defer func() {
		if err != nil {
			s.failCapture(requestID, nonce, c, owner, stagedID, err)
		}
	}()
	src, err := s.Detect(c.SourcePage)
	if err != nil {
		return nil, err
	}
	if c.Provider != src.Provider || c.InstanceID == "" || c.ContextID == "" {
		return nil, Fail("invalid_context", "网盘页面上下文无效")
	}
	actualSource := src
	if len(c.Files) > 10000 || len(c.Cookies) > 512 || len(c.Tokens) > 64 {
		return nil, Fail("invalid_context", "网盘页面数据超出范围")
	}
	for _, f := range c.Files {
		if err := validateFile(f); err != nil {
			return nil, err
		}
	}
	if v := c.Share["shareId"]; v != "" {
		src.ShareID = v
	}
	if v := c.Share["password"]; v != "" {
		src.Password = v
	}
	if v := c.Share["parentId"]; v != "" {
		src.ParentID = v
	}
	info := s.providers[src.Provider].Info()
	hosts := append(append([]string{}, info.Hosts...), info.APIHosts...)
	// Detect has already bound SourcePage to this provider. Only this page's
	// actual host may extend the cookie validation targets, not arbitrary siblings.
	page, _ := url.Parse(src.URL)
	hosts = append(hosts, page.Hostname())
	for _, cookie := range c.Cookies {
		ok := false
		for _, h := range hosts {
			if HostMatches(h, cookie.Domain) {
				ok = true
				break
			}
		}
		if !ok {
			return nil, Fail("invalid_context", "登录信息与网盘域名不一致")
		}
	}
	delete(c.Headers, "Cookie")
	delete(c.Headers, "cookie")
	ss := &Session{ID: randomID(), Capture: clone(c), CreatedAt: time.Now(), chosenInBrowser: requestID != ""}
	var request model.BrowserRequest
	var reconnectRevision int64
	s.mu.Lock()
	if requestID != "" {
		p := s.requests[requestID]
		if p != nil {
			p.update(time.Now())
		}
		if p != owner || !p.ownsCapture(nonce, c) || (p.Request.State != "capturing" && p.Request.State != "ready") || !sameSource(actualSource, p.Request.Source) || !sameSource(src, p.Request.Source) {
			s.mu.Unlock()
			return nil, Fail("expired", "来源页面已变化，请重新同步")
		}
		if p.Request.State == "ready" {
			ss := s.sessions[p.Request.SessionID]
			if s.sessionCurrentLocked(ss) {
				result := &CaptureResult{SessionID: ss.ID, Source: src, Files: publicFiles(ss.Capture.Files), AccountConnection: clone(s.accounts[ss.AccountConnectionID])}
				s.mu.Unlock()
				return result, nil
			}
			s.mu.Unlock()
			return nil, Fail("expired", "来源授权已更新，请重新同步")
		}
		if p.capturingSession != "" {
			s.mu.Unlock()
			return nil, Fail("busy", "正在验证此浏览器会话")
		}
		request, reconnectRevision = p.Request, p.reconnectRevision
	}
	for id, existing := range s.sessions {
		if time.Since(existing.CreatedAt) > 8*time.Hour {
			delete(s.sessions, id)
		}
	}
	if len(s.sessions) >= 128 {
		s.mu.Unlock()
		return nil, Fail("busy", "浏览器会话过多，请重启后重新同步")
	}
	if owner != nil {
		stagedID, owner.capturingSession = ss.ID, ss.ID
	}
	s.mu.Unlock()

	// Revalidate the pending browser document at the credential and session
	// commit points. It can be cancelled or reloaded while verification runs.
	captureCurrent := func() bool {
		if owner == nil {
			return true
		}
		owner.update(time.Now())
		return s.requests[requestID] == owner && owner.ownsCapture(nonce, c) &&
			owner.Request.State == "capturing" && owner.capturingSession == stagedID
	}
	if ss.Capture.AccountID == "" {
		b, _ := json.Marshal([]any{c.InstanceID, c.Cookies, c.Tokens})
		h := sha256.Sum256(b)
		ss.Capture.AccountID = hex.EncodeToString(h[:16])
	}
	var connection *model.AccountConnection
	if request.RememberAccount || request.ReconnectAccountID != "" {
		connection, err = s.saveCapturedAccount(ctx, ctl, src, request, ss, reconnectRevision, captureCurrent)
		if err != nil {
			return nil, err
		}
	} else if online && c.Provider == "quark" && len(c.Cookies) > 0 {
		client := NewAPIClient(ctl, &base.Request{URL: src.URL}, info, ss)
		authCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
		if account := quarkAccountID(authCtx, client, src); account != "" {
			ss.Capture.AccountID = account
		}
		cancel()
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if !captureCurrent() || !s.sessionCurrentLocked(ss) {
		return nil, Fail("expired", "来源页面已变化，请重新同步")
	}
	if len(s.sessions) >= 128 {
		return nil, Fail("busy", "浏览器会话过多，请重启后重新同步")
	}
	s.sessions[ss.ID] = ss
	if owner != nil {
		owner.Request.State = "ready"
		owner.Request.SessionID = ss.ID
		owner.Request.AccountConnectionID = ss.AccountConnectionID
		owner.capturingSession = ""
	}
	return &CaptureResult{SessionID: ss.ID, Source: src, Files: publicFiles(c.Files), AccountConnection: connection}, nil
}
func validateFile(f model.File) error {
	if f.ID == "" || f.Name == "" || f.Size < 0 || strings.ContainsAny(f.Name, "/\\\x00") || f.Name == "." || f.Name == ".." {
		return Fail("invalid_file", "网盘返回了无效的文件信息")
	}
	if strings.HasPrefix(f.Path, "/") || strings.Contains(f.Path, "\\") {
		return Fail("invalid_path", "文件相对路径无效")
	}
	for _, p := range strings.Split(f.Path, "/") {
		if p == ".." || strings.ContainsRune(p, 0) {
			return Fail("invalid_path", "文件相对路径无效")
		}
	}
	return nil
}
func publicFiles(files []model.File) []model.File {
	out := clone(files)
	for i := range out {
		for k, v := range out[i].Meta {
			lower := strings.ToLower(k)
			if strings.Contains(lower, "token") || strings.Contains(lower, "cookie") || strings.Contains(lower, "authorization") || strings.Contains(lower, "url") || strings.Contains(v, "https://") || strings.Contains(v, "http://") {
				delete(out[i].Meta, k)
			}
		}
	}
	return out
}
func (s *Service) session(provider, id, account string) (*Session, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if ss := s.sessions[id]; s.sessionCurrentLocked(ss) && ss.Capture.Provider == provider && (account == "" || ss.Capture.AccountID == account) {
		return clone(ss), nil
	}
	if account != "" {
		var newest *Session
		for _, ss := range s.sessions {
			if ss.Capture.Provider == provider && ss.Capture.AccountID == account && s.sessionCurrentLocked(ss) && (newest == nil || ss.CreatedAt.After(newest.CreatedAt)) {
				newest = ss
			}
		}
		if newest != nil {
			return clone(newest), nil
		}
	}
	return nil, LoginRequired(provider)
}

// Original files are identified by source and file IDs. The provider verifies
// permission to that exact file; transferred copies retain their account check.
func (s *Service) sourceSession(e *model.ReqExtra) *Session {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.transfers[e.BatchID] != nil {
		return nil
	}
	var newest *Session
	for _, ss := range s.sessions {
		if ss.Capture.Provider != e.Provider || !s.sessionCurrentLocked(ss) ||
			(e.AccountConnectionID != "" && ss.AccountConnectionID != e.AccountConnectionID) {
			continue
		}
		src, err := s.Detect(ss.Capture.SourcePage)
		if err != nil {
			continue
		}
		if share := ss.Capture.Share["shareId"]; share != "" {
			src.ShareID = share
		}
		if !sameSource(src, e.Source) {
			continue
		}
		if newest == nil || ss.CreatedAt.After(newest.CreatedAt) {
			newest = ss
		}
	}
	if newest == nil {
		return nil
	}
	return clone(newest)
}

func (s *Service) Resolve(ctx context.Context, ctl *controller.Controller, req *base.Request, e *model.ReqExtra) (result *Download, resultErr error) {
	if err := checkRecoveryContext(ctx); err != nil {
		return nil, err
	}
	defer func() {
		if err := checkRecoveryContext(ctx); err != nil {
			result, resultErr = nil, err
		}
	}()
	if err := validateFile(e.File); err != nil {
		return nil, err
	}
	source, err := s.ValidateSource(e.Source)
	if err != nil {
		return nil, err
	}
	if source.Provider != e.Provider {
		return nil, Fail("invalid_source", "网盘类型与任务不匹配")
	}
	p := s.providers[e.Provider]
	if p == nil {
		return nil, Fail("unsupported", "不支持的网盘类型")
	}
	original := e
	e, err = s.copyRecoveryExtra(e)
	if err != nil {
		return nil, err
	}
	if bp, ok := p.(baiduOriginalResolver); ok && e != original && e.Provider == "baidu" {
		if d, err := s.recoverBaiduOriginal(ctx, ctl, req, original, e, bp); err != nil || d != nil {
			return d, err
		}
	}
	s.mu.Lock()
	deferred := e.Deferred || s.batches[e.BatchID] != nil
	var r *model.TransferReceipt
	if !deferred {
		r = clone(s.transfers[e.BatchID])
	}
	s.mu.Unlock()
	if deferred {
		return s.resolveDeferred(ctx, ctl, req, e, p)
	}
	connID := e.AccountConnectionID
	if r != nil {
		if r.Provider != e.Provider || r.AccountID != e.AccountID || (connID != "" && r.AccountConnectionID != "" && connID != r.AccountConnectionID) {
			return nil, LoginRequired(e.Provider)
		}
		if r.AccountConnectionID != "" {
			connID = r.AccountConnectionID
		}
	}
	ss, err := s.recoverySession(ctx, e.Provider, e.SessionID, e.AccountID, connID)
	if err != nil {
		if acctSession, acctErr := s.managedAccountSession(ctx, e, connID, r != nil); acctErr == nil && acctSession != nil {
			ss, err = acctSession, nil
		}
	}
	if err != nil {
		if transfer.RecoveryLeaseFromContext(ctx) == nil {
			ss = s.sourceSession(e)
			if ss != nil {
				err = nil
			}
		}
	}
	if err != nil {
		return nil, err
	}
	s.mu.Lock()
	key := e.BatchID + ":" + e.File.ID
	cached := s.downloads[key]
	delete(s.downloads, key)
	s.mu.Unlock()
	if cached != nil && (cached.ExpiresAt.IsZero() || time.Now().Before(cached.ExpiresAt)) {
		return cached, nil
	}
	download, err := resolveDownload(ctx, p, s.newAPIClientForSession(ctl, req, p.Info(), ss), ss, e.Source, e.File)
	if currentErr := checkRecoveryContext(ctx); currentErr != nil {
		return nil, currentErr
	}
	if err == nil {
		s.rememberSessionCache(ss, e.Source)
	}
	return download, err
}

func (s *Service) List(ctx context.Context, ctl *controller.Controller, req *base.Request, src model.Source, sessionID, cursor string) (*model.Listing, error) {
	return s.ListWithAccount(ctx, ctl, req, src, sessionID, cursor, "")
}

func (s *Service) ListWithAccount(ctx context.Context, ctl *controller.Controller, req *base.Request, src model.Source, sessionID, cursor, accountConnectionID string) (*model.Listing, error) {
	var err error
	src, err = s.normalizeInputSource(src)
	if err != nil {
		return nil, err
	}
	p := s.providers[src.Provider]
	var ss *Session
	var conn *model.AccountConnection
	if sessionID == "" {
		// Prefer a remembered account connection (explicit or provider default)
		// before falling back to same-share memory cache or guest preview.
		acctSession, acctConn, acctErr := s.openAccountSession(ctx, src.Provider, accountConnectionID, src.URL)
		if acctErr != nil {
			if accountConnectionID != "" {
				return nil, acctErr
			}
			var typed *Error
			if errors.As(acctErr, &typed) && (typed.Code == "keychain_locked" || typed.Code == "account_selection_required") {
				return nil, acctErr
			}
			// If the remembered account is revoked, still allow guest listing
			// for guest-capable providers while signaling account status.
			conn = acctConn
		} else if acctSession != nil {
			ss, conn = acctSession, acctConn
		}
		if ss == nil {
			ss = s.reusableShareSession(src)
		}
		if ss == nil {
			page, err := s.Detect(src.URL)
			if err != nil || page.ShareID == "" || !sameSource(page, src) ||
				(src.Provider != "baidu" && src.Provider != "123pan") {
				return nil, LoginRequired(p.Info().Name)
			}
			// These providers expose share metadata to visitors. The temporary
			// request has no browser credentials or session ID usable by Prepare.
			ss = &Session{}
		}
	} else {
		ss, err = s.session(src.Provider, sessionID, "")
		if err != nil {
			return nil, err
		}
		if accountConnectionID != "" && ss.AccountConnectionID != accountConnectionID {
			return nil, Fail("account_mismatch", "网盘会话与所选账号不一致")
		}
		if ss.AccountConnectionID != "" {
			if c, e := s.Account(ss.AccountConnectionID); e == nil {
				conn = c
			}
		}
	}
	l, err := listProvider(ctx, p, s.newAPIClientForSession(ctl, req, p.Info(), ss), ss, src, cursor)
	if err != nil {
		if conn != nil && ss != nil && ss.AccountConnectionID != "" && isExplicitAccountAuthError(err) {
			// Verify the account independently before concluding it is revoked,
			// so a share-specific rejection never logs out a valid account.
			if verified, verifyErr := s.VerifyAccountConnection(ctx, ctl, req, conn.ID); verifyErr != nil && isExplicitAccountAuthError(verifyErr) {
				return nil, LoginRequired(p.Info().Name)
			} else if verified != nil {
				return nil, err
			}
		}
		return nil, err
	}
	if l == nil {
		return nil, Fail("invalid_response", "网盘没有返回文件列表")
	}
	for _, f := range l.Files {
		if err := validateFile(f); err != nil {
			return nil, err
		}
	}
	l.Files = publicFiles(l.Files)
	l.SessionID = ss.ID
	l.Source = src
	if conn != nil {
		l.AccountConnectionID = conn.ID
		l.AccountDisplayName = conn.DisplayName
		l.AccountStatus = conn.Status
		l.AccountRemembered = conn.AuthMode == AuthModePersistent
		l.AllowAutoTransfer = conn.AllowAutoTransfer
		if src.ShareID != "" && conn.ID == ss.AccountConnectionID && conn.AuthRevision == ss.AuthRevision && conn.IdentityVerified && ss.IdentityVerified &&
			conn.Status == AccountStatusActive && conn.AuthMode == AuthModePersistent && conn.AccountID != "" && conn.AccountID == ss.Capture.AccountID && !l.OwnedShare {
			choice := conn.TransferDefault
			l.TransferDefault = &choice
		}
	}
	s.rememberSessionCache(ss, src)
	return l, nil
}

type Prepared struct {
	Reqs        []*base.CreateTaskBatchItem `json:"reqs"`
	BatchID     string                      `json:"batchId"`
	OperationID string                      `json:"operationId,omitempty"`
}

type PrepareOptions struct {
	OperationID            string
	AccountConnectionID    string
	AllowTemporaryTransfer bool
}

func (s *Service) GetPreparedOperation(operationID string) (*storedOperation, error) {
	if strings.TrimSpace(operationID) == "" {
		return nil, Fail("not_found", "操作记录不存在")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	op := s.operations[operationID]
	if op == nil {
		return nil, Fail("not_found", "操作记录不存在")
	}
	return clone(op), nil
}

func prepareIntentHash(src model.Source, accountKey string, selected []model.File, opts *base.Options, allowTransfer bool) string {
	type intentFile struct {
		ID    string `json:"id"`
		Name  string `json:"name"`
		Path  string `json:"path,omitempty"`
		Size  int64  `json:"size"`
		IsDir bool   `json:"isDir"`
	}
	items := make([]intentFile, 0, len(selected))
	for _, f := range selected {
		items = append(items, intentFile{ID: f.ID, Name: f.Name, Path: f.Path, Size: f.Size, IsDir: f.IsDir})
	}
	pathVal, nameVal := "", ""
	if opts != nil {
		pathVal, nameVal = opts.Path, opts.Name
	}
	b, _ := json.Marshal(struct {
		Provider               string       `json:"provider"`
		URL                    string       `json:"url"`
		ShareID                string       `json:"shareId,omitempty"`
		ParentID               string       `json:"parentId,omitempty"`
		AllowTemporaryTransfer bool         `json:"allowTemporaryTransfer,omitempty"`
		AccountKey             string       `json:"accountKey,omitempty"`
		Path                   string       `json:"path,omitempty"`
		Name                   string       `json:"name,omitempty"`
		Files                  []intentFile `json:"files"`
	}{src.Provider, src.URL, src.ShareID, src.ParentID, allowTransfer, accountKey, pathVal, nameVal, items})
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

func (s *Service) Prepare(ctx context.Context, ctl *controller.Controller, req *base.Request, src model.Source, sessionID string, selected []model.File, opts *base.Options) (*Prepared, error) {
	return s.PrepareWithOptions(ctx, ctl, req, src, sessionID, selected, opts, PrepareOptions{})
}

func (s *Service) PrepareWithOptions(ctx context.Context, ctl *controller.Controller, req *base.Request, src model.Source, sessionID string, selected []model.File, opts *base.Options, prepOpts PrepareOptions) (*Prepared, error) {
	var err error
	src, err = s.normalizeInputSource(src)
	if err != nil {
		return nil, err
	}
	if len(selected) == 0 {
		return nil, Fail("empty_selection", "请先选择要下载的文件")
	}
	var ss *Session
	if sessionID != "" {
		ss, err = s.session(src.Provider, sessionID, "")
		// A preview can outlive its in-memory session. Restore only the
		// explicitly bound account, never the current provider default.
		if err != nil && prepOpts.AccountConnectionID != "" {
			s.mu.Lock()
			prior := s.sessions[sessionID]
			compatible := prior == nil || (prior.Capture.Provider == src.Provider && prior.AccountConnectionID == prepOpts.AccountConnectionID)
			s.mu.Unlock()
			if !compatible {
				return nil, Fail("account_mismatch", "原会话与所选账号不一致，请重新选择")
			}
			ss, _, err = s.openAccountSession(ctx, src.Provider, prepOpts.AccountConnectionID, src.URL)
			if err == nil && (ss == nil || !ss.IdentityVerified) {
				return nil, LoginRequired(src.Provider)
			}
		}
	} else if prepOpts.AccountConnectionID != "" {
		ss, _, err = s.openAccountSession(ctx, src.Provider, prepOpts.AccountConnectionID, src.URL)
	} else {
		ss, _, err = s.openAccountSession(ctx, src.Provider, "", src.URL)
		if err == nil && ss == nil {
			err = LoginRequired(src.Provider)
		}
	}
	if err != nil {
		return nil, err
	}
	if prepOpts.AccountConnectionID != "" && prepOpts.AccountConnectionID != ss.AccountConnectionID {
		return nil, Fail("account_mismatch", "当前网盘会话与所选账号不一致")
	}
	accountKey := ss.AccountConnectionID
	if accountKey == "" {
		accountKey = ss.Capture.AccountID
	}
	opID := strings.TrimSpace(prepOpts.OperationID)
	intentHash := ""
	if opID != "" {
		intentHash = prepareIntentHash(src, accountKey, selected, opts, prepOpts.AllowTemporaryTransfer)
		s.mu.Lock()
		existing := s.operations[opID]
		if existing != nil {
			matches := existing.Operation.IntentHash == intentHash && existing.Operation.Source.Password == src.Password
			outCopy := clone(&existing.Prepared)
			s.mu.Unlock()
			if !matches {
				return nil, Fail("operation_conflict", "相同的操作标识对应了不同的下载选择，请查询原操作")
			}
			return outCopy, nil
		}
		s.mu.Unlock()
	}

	p := s.providers[src.Provider]
	client := s.newAPIClientForSession(ctl, req, p.Info(), ss)
	files := []model.File{}
	seen := map[string]bool{}
	var walk func(model.File, int) error
	walk = func(f model.File, depth int) error {
		if err := validateFile(f); err != nil {
			return err
		}
		if depth > 64 || len(files) >= 10000 {
			return Fail("too_many_files", "目录层级或文件数量超出本次下载范围")
		}
		key := f.ID
		if seen[key] {
			return nil
		}
		seen[key] = true
		if !f.IsDir {
			files = append(files, f)
			return nil
		}
		sub := src
		sub.ParentID = f.ID
		cursor := ""
		pages := map[string]bool{}
		for {
			if pages[cursor] {
				return Fail("invalid_pagination", "网盘目录分页重复，请重试")
			}
			pages[cursor] = true
			l, e := listProvider(ctx, p, client, ss, sub, cursor)
			if e != nil {
				return e
			}
			if l == nil {
				return Fail("invalid_response", "目录文件列表为空")
			}
			for _, child := range l.Files {
				child.Path = path.Join(f.Path, f.Name, child.Path)
				if e = walk(child, depth+1); e != nil {
					return e
				}
			}
			if l.NextPage == "" {
				break
			}
			cursor = l.NextPage
		}
		return nil
	}
	for _, f := range selected {
		if err = walk(f, 0); err != nil {
			return nil, err
		}
	}
	if len(files) == 0 {
		return nil, Fail("empty_selection", "所选目录没有可下载文件")
	}
	s.rememberSessionCache(ss, src)
	batch := randomID()
	// Unify single-file and multi-file/directory shares onto the same durable
	// intent path: persist the manifest BEFORE any link resolution or remote
	// transfer write can occur.
	deferred := src.ShareID != ""
	if opts == nil {
		opts = &base.Options{}
	}
	out := &Prepared{BatchID: batch, OperationID: opID, Reqs: []*base.CreateTaskBatchItem{}}
	for _, f := range publicFiles(files) {
		e := &model.ReqExtra{
			Provider:            src.Provider,
			Source:              src,
			File:                f,
			SessionID:           ss.ID,
			AccountID:           ss.Capture.AccountID,
			AccountConnectionID: ss.AccountConnectionID,
			AuthRevision:        ss.AuthRevision,
			BatchID:             batch,
			OperationID:         opID,
			Deferred:            deferred,
		}
		fileOpts := opts.Clone()
		if fileOpts.Name == "" {
			fileOpts.Name = f.Name
		}
		out.Reqs = append(out.Reqs, &base.CreateTaskBatchItem{Req: &base.Request{URL: src.URL, Protocol: "netdisk", Extra: e, Proxy: req.Proxy}, Opts: fileOpts})
	}
	if !deferred && opID == "" {
		return out, nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if prior := s.operations[opID]; prior != nil {
		if prior.Operation.IntentHash != intentHash || prior.Operation.Source.Password != src.Password {
			return nil, Fail("operation_conflict", "相同的操作标识对应了不同的下载选择，请查询原操作")
		}
		return clone(&prior.Prepared), nil
	}
	if deferred {
		s.batches[batch] = newDeferredBatch(src, ss, files, prepOpts.AllowTemporaryTransfer)
	}
	var prunedID string
	var pruned *storedOperation
	if opID != "" {
		s.operations[opID] = &storedOperation{
			Operation: model.PreparedOperation{
				Version:             1,
				OperationID:         opID,
				IntentHash:          intentHash,
				BatchID:             batch,
				Provider:            src.Provider,
				Source:              src,
				AccountConnectionID: ss.AccountConnectionID,
				State:               "accepted",
				CreatedAt:           time.Now(),
			},
			Prepared: clone(*out),
		}
		if len(s.operations) > 256 {
			for k, v := range s.operations {
				if k != opID && (pruned == nil || v.Operation.CreatedAt.Before(pruned.Operation.CreatedAt)) {
					prunedID, pruned = k, v
				}
			}
			if pruned != nil {
				delete(s.operations, prunedID)
			}
		}
	}
	if err = s.persistLocked(); err != nil {
		if deferred {
			delete(s.batches, batch)
		}
		if opID != "" {
			delete(s.operations, opID)
		}
		if pruned != nil {
			s.operations[prunedID] = pruned
		}
		return nil, err
	}
	return out, nil
}
func (s *Service) SetStateStore(store fetcher.ProtocolStateStore) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.state = store
	var v struct {
		StateVersion int                                 `json:"stateVersion,omitempty"`
		Transfers    map[string]*model.TransferReceipt   `json:"transfers"`
		Batches      map[string]*deferredBatch           `json:"batches,omitempty"`
		Accounts     map[string]*model.AccountConnection `json:"accounts,omitempty"`
		Operations   map[string]*storedOperation         `json:"operations,omitempty"`
	}
	if ok, err := store.Load(&v); ok && err == nil {
		if v.Transfers != nil {
			s.transfers = v.Transfers
		}
		if v.Batches != nil {
			s.batches = v.Batches
		}
		if v.Accounts != nil {
			s.accounts = v.Accounts
		}
		if v.Operations != nil {
			s.operations = v.Operations
		}
		for _, b := range s.batches {
			if b.State == "transferring" {
				b.State = "transfer_failed"
			}
		}
		for _, r := range s.transfers {
			if r.State == "transferring" {
				r.State = "transfer_failed"
				r.Message = deferredFailureMessage
			}
			if r.State == "cleaning" {
				r.State = "cleanup_failed"
				r.Message = "下载完成，临时副本待清理"
			}
		}
	}
}

// PublicFile strips ephemeral provider authorization from persisted recipes.
func PublicFile(file model.File) model.File { return publicFiles([]model.File{file})[0] }
func (s *Service) persistLocked() error {
	if s.state == nil {
		return nil
	}
	return s.state.Save(struct {
		StateVersion int                                 `json:"stateVersion,omitempty"`
		Transfers    map[string]*model.TransferReceipt   `json:"transfers"`
		Batches      map[string]*deferredBatch           `json:"batches,omitempty"`
		Accounts     map[string]*model.AccountConnection `json:"accounts,omitempty"`
		Operations   map[string]*storedOperation         `json:"operations,omitempty"`
	}{2, clone(s.transfers), clone(s.batches), clone(s.accounts), clone(s.operations)})
}
func (s *Service) Transfers() []*model.TransferReceipt {
	s.mu.Lock()
	defer s.mu.Unlock()
	v := []*model.TransferReceipt{}
	for _, r := range s.transfers {
		v = append(v, clone(r))
	}
	return v
}

// RecordPublishedFile accounts for an already verified, published local output
// without performing network operations. The caller owns the live run and
// calls Complete for cleanup after the task completion commit.
func (s *Service) RecordPublishedFile(e *model.ReqExtra) error {
	copyExtra, err := s.copyRecoveryExtra(e)
	if err != nil {
		return err
	}
	s.mu.Lock()
	deferred := e.Deferred || s.batches[e.BatchID] != nil
	s.mu.Unlock()
	if deferred {
		if _, err = s.recordDeferredMember(e); err != nil {
			return err
		}
	}
	if copyExtra != e {
		_, err = s.recordDeferredMember(copyExtra)
	}
	return err
}

func (s *Service) Complete(ctx context.Context, ctl *controller.Controller, req *base.Request, e *model.ReqExtra) error {
	copyExtra, err := s.copyRecoveryExtra(e)
	if err != nil {
		return err
	}
	if copyExtra != e {
		connID := copyExtra.AccountConnectionID
		if _, err := s.recoverySessionForBatch(ctx, copyExtra.Provider, copyExtra.SessionID, copyExtra.AccountID, copyExtra.BatchID, connID); err != nil {
			if _, acctErr := s.managedAccountSession(ctx, copyExtra, connID, true); acctErr != nil {
				return err
			}
		}
		if err := s.completeDeferred(ctx, ctl, req, e); err != nil {
			return err
		}
		copyReq := clone(req)
		copyReq.Extra = copyExtra
		return s.completeDeferred(ctx, ctl, copyReq, copyExtra)
	}
	if transfer.RecoveryLeaseFromContext(ctx) != nil {
		s.mu.Lock()
		b := s.batches[e.BatchID]
		r := s.transfers[e.BatchID]
		connID := e.AccountConnectionID
		if connID == "" && b != nil {
			connID = b.AccountConnectionID
		}
		if r != nil && r.AccountConnectionID != "" {
			connID = r.AccountConnectionID
		}
		isCopy := r != nil || (b != nil && (len(b.Copies) > 0 || b.State != "planned" || b.OriginalBatch != ""))
		s.mu.Unlock()
		if connID != "" && e.AccountConnectionID != "" && connID != e.AccountConnectionID {
			return LoginRequired(e.Provider)
		}
		if _, err := s.recoverySession(ctx, e.Provider, e.SessionID, e.AccountID, connID); err != nil {
			if _, acctErr := s.managedAccountSession(ctx, e, connID, isCopy); acctErr != nil {
				return err
			}
		}
	}
	s.mu.Lock()
	deferred := e.Deferred || s.batches[e.BatchID] != nil
	s.mu.Unlock()
	if deferred {
		return s.completeDeferred(ctx, ctl, req, e)
	}
	s.mu.Lock()
	r := s.transfers[e.BatchID]
	if r == nil {
		s.mu.Unlock()
		return nil
	}
	if transfer.RecoveryLeaseFromContext(ctx) != nil && (r.Provider != e.Provider || r.AccountID != e.AccountID) {
		s.mu.Unlock()
		return LoginRequired(e.Provider)
	}
	left := []string{}
	for _, id := range r.Remaining {
		if id != e.File.ID {
			left = append(left, id)
		}
	}
	r.Remaining = left
	err = s.persistLocked()
	ready := err == nil && len(left) == 0
	s.mu.Unlock()
	if err != nil {
		return err
	}
	if ready {
		if cleanErr := s.Cleanup(ctx, ctl, req, e.BatchID); cleanErr != nil {
			return &CleanupError{Err: cleanErr}
		}
	}
	return nil
}
func (s *Service) Cleanup(ctx context.Context, ctl *controller.Controller, req *base.Request, batch string) error {
	var taskSession, taskConnID string
	var taskProvider, taskAccount string
	if err := checkRecoveryContext(ctx); err != nil {
		return err
	}
	if req != nil && req.Extra != nil {
		raw, err := json.Marshal(req.Extra)
		var extra model.ReqExtra
		if err == nil && json.Unmarshal(raw, &extra) == nil && extra.BatchID == batch {
			taskSession, taskConnID, taskProvider, taskAccount = extra.SessionID, extra.AccountConnectionID, extra.Provider, extra.AccountID
		}
	}
	if transfer.RecoveryLeaseFromContext(ctx) != nil && taskSession == "" && taskConnID == "" {
		return Fail("login_required", "请重新同步原网盘账号")
	}
	s.mu.Lock()
	r := clone(s.transfers[batch])
	if r == nil {
		s.mu.Unlock()
		return Fail("not_found", "转存记录不存在")
	}
	if (taskSession != "" || taskConnID != "") && (taskProvider != r.Provider || taskAccount != r.AccountID ||
		(taskConnID != "" && r.AccountConnectionID != "" && taskConnID != r.AccountConnectionID)) {
		s.mu.Unlock()
		return LoginRequired(r.Provider)
	}
	if len(r.Remaining) > 0 || len(r.PendingTasks) > 0 {
		s.mu.Unlock()
		return Fail("in_use", "此批次还有文件未下载完成，临时副本继续保留")
	}
	if b := s.batches[batch]; b != nil && (len(b.Remaining) > 0 || b.State != "downloading" || r.State == "transfer_failed" || r.State == "transferring") {
		s.mu.Unlock()
		return Fail("in_use", "此批次转存或下载未确认完成，临时副本继续保留")
	}
	if r.State == "cleaned" || r.State == "cleaning" {
		s.mu.Unlock()
		return nil
	}
	s.transfers[batch].State = "cleaning"
	if err := s.persistLocked(); err != nil {
		s.transfers[batch].State = "cleanup_failed"
		s.mu.Unlock()
		return err
	}
	s.mu.Unlock()
	ss, err := s.recoverySessionForBatch(ctx, r.Provider, taskSession, r.AccountID, batch, r.AccountConnectionID)
	if err != nil {
		connID := r.AccountConnectionID
		if connID == "" {
			connID = taskConnID
		}
		dummy := &model.ReqExtra{Provider: r.Provider, Source: r.Source, AccountID: r.AccountID, AccountConnectionID: connID, BatchID: batch}
		if acctSession, acctErr := s.managedAccountSession(ctx, dummy, connID, true); acctErr == nil && acctSession != nil {
			ss, err = acctSession, nil
		}
	}
	if err == nil {
		p := s.providers[r.Provider]
		if p == nil {
			err = fmt.Errorf("不支持的网盘类型")
		} else {
			err = p.Cleanup(ctx, s.newAPIClientForSession(ctl, req, p.Info(), ss), ss, r)
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	current := s.transfers[batch]
	if err != nil {
		current.State = "cleanup_failed"
		current.Message = err.Error()
		if s.batches[batch] != nil {
			// Provider transport errors may contain signed request URLs.
			current.Message = "下载完成，临时副本待清理"
		}
	} else {
		current.State = "cleaned"
		current.Message = ""
	}
	if saveErr := s.persistLocked(); saveErr != nil && err == nil {
		err = saveErr
	}
	return err
}
func (s *Service) Close() {
	s.mu.Lock()
	s.sessions = map[string]*Session{}
	s.requests = map[string]*pending{}
	s.downloads = map[string]*Download{}
	s.credCache = map[string]*storedCredentials{}
	s.mu.Unlock()
}
