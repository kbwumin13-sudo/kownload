package netdisk

import (
	"context"
	"encoding/json"
	"errors"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/GopeedLab/gopeed/internal/controller"
	"github.com/GopeedLab/gopeed/internal/transfer"
	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

const (
	accountConnectionVersion = 1
	storedCredentialsVersion = 1

	AuthModePersistent  = "browser_persistent"
	AuthModeSessionOnly = "session_only"

	AccountStatusActive            = "active"
	AccountStatusNeedsVerification = "needs_verification"
	AccountStatusRevoked           = "revoked"
	AccountStatusPendingSave       = "pending_save"
	AccountStatusKeychainLocked    = "keychain_locked"
)

// storedCredentials is persisted strictly inside SecretStore (macOS Keychain)
// and kept in process memory only while active. Never written to protocol_state.
type storedCredentials struct {
	Version      int               `json:"version"`
	Provider     string            `json:"provider"`
	AccountID    string            `json:"accountId,omitempty"`
	AuthRevision int64             `json:"authRevision"`
	Browser      string            `json:"browser,omitempty"`
	InstanceID   string            `json:"instanceId,omitempty"`
	Cookies      []model.Cookie    `json:"cookies,omitempty"`
	Tokens       map[string]string `json:"tokens,omitempty"`
	Headers      map[string]string `json:"headers,omitempty"`
	SavedAt      time.Time         `json:"savedAt"`
}

type accountFlight struct {
	done chan struct{}
	conn *model.AccountConnection
	err  error
}

// SetSecretStore overrides the credential store (e.g. for tests or platform setup).
func (s *Service) SetSecretStore(store SecretStore) {
	s.mu.Lock()
	s.secrets = store
	s.mu.Unlock()
}

// SetDatasetID binds the platform Keychain scope to the active dataset identity.
func (s *Service) SetDatasetID(datasetID string) {
	s.mu.Lock()
	s.datasetID = strings.TrimSpace(datasetID)
	if s.secrets == nil && s.datasetID != "" {
		s.secrets = NewPlatformSecretStore(s.datasetID)
	}
	s.mu.Unlock()
}

func (s *Service) secretStore() SecretStore {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.secrets
}

func (s *Service) Accounts() []*model.AccountConnection {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]*model.AccountConnection, 0, len(s.accounts))
	for _, a := range s.accounts {
		out = append(out, clone(a))
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Provider != out[j].Provider {
			return out[i].Provider < out[j].Provider
		}
		if out[i].IsDefault != out[j].IsDefault {
			return out[i].IsDefault
		}
		return out[i].CreatedAt.Before(out[j].CreatedAt)
	})
	return out
}

func (s *Service) Account(id string) (*model.AccountConnection, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	a := s.accounts[id]
	if a == nil {
		return nil, Fail("not_found", "网盘账号连接不存在")
	}
	return clone(a), nil
}

func (s *Service) SetDefaultAccount(id string) (*model.AccountConnection, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	target := s.accounts[id]
	if target == nil {
		return nil, Fail("not_found", "网盘账号连接不存在")
	}
	snapshot := clone(s.accounts)
	for _, a := range s.accounts {
		if a.Provider == target.Provider {
			a.IsDefault = (a.ID == id)
			a.UpdatedAt = time.Now()
		}
	}
	if err := s.persistLocked(); err != nil {
		s.accounts = snapshot
		return nil, err
	}
	return clone(target), nil
}

func (s *Service) SetAccountTransferPolicy(id string, allow bool) (*model.AccountConnection, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	target := s.accounts[id]
	if target == nil {
		return nil, Fail("not_found", "网盘账号连接不存在")
	}
	if allow && (!target.IdentityVerified || target.AccountID == "" || target.Status != AccountStatusActive || target.AuthMode != AuthModePersistent) {
		return nil, Fail("transfer_identity_required", "请先连接并验证这个账号，再保存转存偏好")
	}
	// Do not upgrade legacy capture flags into a preselected download choice.
	prevDefault := target.TransferDefault
	target.TransferDefault = allow
	prevAllow, prevUpdated := target.AllowAutoTransfer, target.UpdatedAt
	target.AllowAutoTransfer = allow
	target.UpdatedAt = time.Now()
	if err := s.persistLocked(); err != nil {
		target.TransferDefault = prevDefault
		target.AllowAutoTransfer, target.UpdatedAt = prevAllow, prevUpdated
		return nil, err
	}
	// Update live sessions bound to this connection so active dialogs see the change.
	for _, ss := range s.sessions {
		if ss.AccountConnectionID == id {
			ss.AllowAutoTransfer = allow
		}
	}
	return clone(target), nil
}

type RemoveAccountResult struct {
	Removed         bool `json:"removed"`
	AffectedBatches int  `json:"affectedBatches"`
}

// RemoveAccount deletes the Keychain secret, invalidates in-memory credentials
// and sessions for this connection, and removes the saved connection metadata.
// Existing tasks, checkpoints, and transfer receipts are preserved intact.
func (s *Service) RemoveAccount(ctx context.Context, id string) (*RemoveAccountResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	target := s.accounts[id]
	if target == nil {
		return nil, Fail("not_found", "网盘账号连接不存在")
	}
	if s.secrets != nil && target.SecretRef != "" {
		if err := s.secrets.Delete(ctx, target.SecretRef); err != nil {
			if errors.Is(err, ErrKeychainLocked) {
				return nil, Fail("keychain_locked", "macOS 钥匙串已锁定，请解锁后重试移除账号")
			}
			return nil, Fail("keychain_error", "删除钥匙串凭据失败，请重试")
		}
	}

	snapshot := clone(s.accounts)
	provider := target.Provider
	wasDefault := target.IsDefault
	accountID := target.AccountID

	delete(s.accounts, id)
	delete(s.credCache, id)
	for sid, ss := range s.sessions {
		if ss.AccountConnectionID == id {
			delete(s.sessions, sid)
		}
	}
	// If the removed connection was default and another active connection exists
	// for the same provider, leave default unset if multiple remain so the user
	// chooses explicitly; if only one remains, promote it.
	if wasDefault {
		remaining := []*model.AccountConnection{}
		for _, a := range s.accounts {
			if a.Provider == provider {
				remaining = append(remaining, a)
			}
		}
		if len(remaining) == 1 {
			remaining[0].IsDefault = true
			remaining[0].UpdatedAt = time.Now()
		}
	}
	if err := s.persistLocked(); err != nil {
		s.accounts = snapshot
		return nil, err
	}
	affected := 0
	for _, b := range s.batches {
		if b.Source.Provider == provider && (b.AccountConnectionID == id || (accountID != "" && b.AccountID == accountID)) && len(b.Remaining) > 0 {
			affected++
		}
	}
	for _, r := range s.transfers {
		if r.Provider == provider && (r.AccountConnectionID == id || (accountID != "" && r.AccountID == accountID)) && r.State != "cleaned" {
			affected++
		}
	}
	return &RemoveAccountResult{Removed: true, AffectedBatches: affected}, nil
}

// filterReusableCredentials strips share-specific tokens, files, and foreign
// cookies so only minimal long-term auth material is stored in Keychain.
func filterReusableCredentials(provider string, info model.ProviderInfo, c model.Capture, accountID string, revision int64) *storedCredentials {
	allowedHosts := append(append([]string{}, info.Hosts...), info.APIHosts...)
	cookies := make([]model.Cookie, 0, len(c.Cookies))
	for _, ck := range c.Cookies {
		if ck.Name == "" || ck.Value == "" || ck.Domain == "" {
			continue
		}
		ok := false
		for _, h := range allowedHosts {
			if HostMatches(h, ck.Domain) {
				ok = true
				break
			}
		}
		if !ok {
			continue
		}
		cookies = append(cookies, ck)
	}
	tokens := map[string]string{}
	for _, k := range reusableTokenKeys(provider) {
		if v := c.Tokens[k]; v != "" {
			tokens[k] = v
		}
	}
	return &storedCredentials{
		Version:      storedCredentialsVersion,
		Provider:     provider,
		AccountID:    accountID,
		AuthRevision: revision,
		Browser:      c.Browser,
		InstanceID:   c.InstanceID,
		Cookies:      cookies,
		Tokens:       tokens,
		SavedAt:      time.Now(),
	}
}

func reusableTokenKeys(provider string) []string {
	switch provider {
	case "baidu":
		return []string{"access_token", "accessToken", "baidu_access_token", "refresh_token", "bdstoken"}
	case "quark":
		return []string{}
	default:
		return []string{"access_token", "accessToken"}
	}
}

func isRotatableAuthCookie(provider, name string) bool {
	switch provider {
	case "baidu":
		switch name {
		case "BDUSS", "BDUSS_BFESS", "STOKEN", "PANPSC", "BAIDUID", "BAIDUID_BFESS", "csrfToken", "ndut_fmt":
			return true
		}
	case "quark":
		switch name {
		case "__puus", "__pus", "__kp", "__kps", "__pugs", "b-user-id", "__uid":
			return true
		}
	}
	return false
}

func (s *Service) newAPIClientForSession(ctl *controller.Controller, req *base.Request, info model.ProviderInfo, ss *Session) *APIClient {
	client := NewAPIClient(ctl, req, info, ss)
	if ss != nil && ss.AccountConnectionID != "" && ss.AuthRevision > 0 {
		connID, rev, provider := ss.AccountConnectionID, ss.AuthRevision, info.ID
		client.onCookiesUpdated = func(updated []model.Cookie) {
			s.handleRotatedCookies(connID, provider, rev, updated)
		}
	}
	return client
}

func (s *Service) handleRotatedCookies(connID, provider string, expectedRevision int64, updated []model.Cookie) {
	if connID == "" || len(updated) == 0 {
		return
	}
	filtered := make([]model.Cookie, 0, len(updated))
	for _, ck := range updated {
		if ck.Name != "" && ck.Value != "" && isRotatableAuthCookie(provider, ck.Name) {
			filtered = append(filtered, ck)
		}
	}
	if len(filtered) == 0 {
		return
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	conn := s.accounts[connID]
	if conn == nil || conn.Provider != provider || conn.AuthMode != AuthModePersistent || conn.AuthRevision != expectedRevision || conn.Status == AccountStatusRevoked {
		return
	}
	creds := s.credCache[connID]
	if !credentialsMatchAccount(creds, conn) {
		return
	}
	merged := clone(creds)
	changed := false
	for _, incoming := range filtered {
		found := false
		for i := range merged.Cookies {
			if merged.Cookies[i].Name == incoming.Name && strings.EqualFold(merged.Cookies[i].Domain, incoming.Domain) {
				if merged.Cookies[i].Value != incoming.Value || (incoming.Expires > 0 && merged.Cookies[i].Expires != incoming.Expires) {
					merged.Cookies[i].Value = incoming.Value
					if incoming.Expires > 0 {
						merged.Cookies[i].Expires = incoming.Expires
					}
					if incoming.Path != "" {
						merged.Cookies[i].Path = incoming.Path
					}
					changed = true
				}
				found = true
				break
			}
		}
		if !found {
			// Also match by cookie name when server widens/narrows domain (e.g. .quark.cn vs drive-pc.quark.cn).
			for i := range merged.Cookies {
				if merged.Cookies[i].Name == incoming.Name {
					if merged.Cookies[i].Value != incoming.Value {
						merged.Cookies[i].Value = incoming.Value
						if incoming.Expires > 0 {
							merged.Cookies[i].Expires = incoming.Expires
						}
						changed = true
					}
					found = true
					break
				}
			}
		}
		if !found {
			merged.Cookies = append(merged.Cookies, incoming)
			changed = true
		}
	}
	if !changed && conn.Status != AccountStatusPendingSave {
		return
	}
	merged.SavedAt = time.Now()
	// Always keep the fresh rotated credential in memory immediately.
	s.credCache[connID] = merged
	// Update any live sessions bound to this connection + revision.
	for _, ss := range s.sessions {
		if ss.AccountConnectionID == connID && ss.AuthRevision == expectedRevision {
			ss.Capture.Cookies = clone(merged.Cookies)
		}
	}
	s.saveRotatedCredentialsLocked(context.Background(), conn, merged)
}

// Mark the current secret as pending before writing its replacement. A crash
// during either write leaves a pending record that cannot reload old material.
func (s *Service) saveRotatedCredentialsLocked(ctx context.Context, conn *model.AccountConnection, creds *storedCredentials) {
	if conn.Status != AccountStatusPendingSave {
		conn.Status = AccountStatusPendingSave
		conn.LastError = "keychain_write_failed"
		conn.UpdatedAt = time.Now()
	}
	if err := s.persistLocked(); err != nil {
		return
	}
	if s.secrets == nil || conn.SecretRef == "" {
		return
	}
	payload, err := json.Marshal(creds)
	if err != nil {
		return
	}
	if err := s.secrets.Put(ctx, conn.SecretRef, payload); err != nil {
		if errors.Is(err, ErrKeychainLocked) && conn.LastError != "keychain_locked" {
			conn.LastError = "keychain_locked"
			_ = s.persistLocked()
		}
		return
	}
	conn.Status = AccountStatusActive
	conn.LastError = ""
	conn.UpdatedAt = time.Now()
	if err := s.persistLocked(); err != nil {
		conn.Status = AccountStatusPendingSave
		conn.LastError = "keychain_write_failed"
	}
}

func credentialsMatchAccount(creds *storedCredentials, conn *model.AccountConnection) bool {
	return creds != nil && creds.Version == storedCredentialsVersion && creds.Provider == conn.Provider && conn.AuthMode == AuthModePersistent && conn.AuthRevision > 0 &&
		creds.AuthRevision == conn.AuthRevision && (!conn.IdentityVerified || (conn.AccountID != "" && creds.AccountID == conn.AccountID))
}

func (s *Service) loadAccountCredentials(ctx context.Context, connID string) (*storedCredentials, *model.AccountConnection, error) {
	s.mu.Lock()
	conn := s.accounts[connID]
	if conn == nil {
		s.mu.Unlock()
		return nil, nil, Fail("not_found", "网盘账号连接不存在")
	}
	if conn.Status == AccountStatusRevoked {
		connCopy := clone(conn)
		s.mu.Unlock()
		return nil, connCopy, LoginRequired(connCopy.Provider)
	}
	if cached := s.credCache[connID]; credentialsMatchAccount(cached, conn) {
		if conn.Status == AccountStatusPendingSave {
			s.saveRotatedCredentialsLocked(ctx, conn, cached)
		}
		out, connCopy := clone(cached), clone(conn)
		s.mu.Unlock()
		return out, connCopy, nil
	}
	store, connCopy := s.secrets, clone(conn)
	s.mu.Unlock()

	if connCopy.Status == AccountStatusPendingSave || store == nil || connCopy.SecretRef == "" {
		return nil, connCopy, Fail("login_required", "账号凭据未完成保存，请重新连接账号")
	}
	raw, err := store.Get(ctx, connCopy.SecretRef)
	s.mu.Lock()
	defer s.mu.Unlock()
	current := s.accounts[connID]
	if current == nil || current.AuthRevision != connCopy.AuthRevision || current.SecretRef != connCopy.SecretRef ||
		current.Status == AccountStatusRevoked || current.Status == AccountStatusPendingSave {
		return nil, clone(current), LoginRequired(connCopy.Provider)
	}
	// Another reader may have loaded the secret and rotated it while this
	// reader was in Keychain. Prefer the current cache over that earlier read.
	if cached := s.credCache[connID]; credentialsMatchAccount(cached, current) {
		return clone(cached), clone(current), nil
	}
	if err != nil {
		if errors.Is(err, ErrKeychainLocked) {
			current.Status = AccountStatusKeychainLocked
			current.LastError = "keychain_locked"
			current.UpdatedAt = time.Now()
			_ = s.persistLocked()
			return nil, clone(current), Fail("keychain_locked", "无法读取已保存的登录，请解锁钥匙串或重新连接网盘账号")
		}
		if errors.Is(err, ErrSecretNotFound) {
			current.Status = AccountStatusRevoked
			current.LastError = "secret_missing"
			current.UpdatedAt = time.Now()
			_ = s.persistLocked()
		}
		return nil, clone(current), Fail("login_required", "已保存的账号凭据不可用，请重新连接账号")
	}
	var loaded storedCredentials
	if err := json.Unmarshal(raw, &loaded); err != nil || !credentialsMatchAccount(&loaded, current) {
		current.Status = AccountStatusRevoked
		current.LastError = "secret_mismatch"
		current.UpdatedAt = time.Now()
		_ = s.persistLocked()
		return nil, clone(current), Fail("login_required", "保存的授权版本或账号不一致，请重新连接账号")
	}
	s.credCache[connID] = clone(&loaded)
	if current.Status == AccountStatusKeychainLocked {
		current.Status = AccountStatusActive
		current.LastError = ""
		current.UpdatedAt = time.Now()
		_ = s.persistLocked()
	}
	return &loaded, clone(current), nil
}

// buildSessionFromCredentials constructs a clean per-share or per-operation
// session from a remembered account. Share tokens from other shares are never copied.
func (s *Service) buildSessionFromCredentials(creds *storedCredentials, conn *model.AccountConnection, sourceURL string) *Session {
	s.mu.Lock()
	defer s.mu.Unlock()
	current := s.accounts[conn.ID]
	if current == nil || current.SecretRef != conn.SecretRef || current.Status == AccountStatusRevoked || !credentialsMatchAccount(creds, current) {
		return nil
	}
	conn = current
	if cached := s.credCache[conn.ID]; credentialsMatchAccount(cached, conn) {
		creds = cached
	}
	accountTag := ""
	if conn.IdentityVerified && conn.AccountID != "" {
		accountTag = conn.AccountID
	} else if creds != nil && creds.AccountID != "" {
		accountTag = creds.AccountID
	} else if conn.ID != "" {
		accountTag = "local:" + conn.ID
	}
	capture := model.Capture{
		Provider:   conn.Provider,
		SourcePage: sourceURL,
		Browser:    creds.Browser,
		InstanceID: creds.InstanceID,
		ContextID:  "account:" + conn.ID,
		AccountID:  accountTag,
		Cookies:    clone(creds.Cookies),
		Tokens:     clone(creds.Tokens),
		Headers:    map[string]string{},
		Share:      map[string]string{},
	}
	if capture.Tokens == nil {
		capture.Tokens = map[string]string{}
	}
	ss := &Session{
		ID:                  randomID(),
		Capture:             capture,
		CreatedAt:           time.Now(),
		chosenInBrowser:     true,
		AccountConnectionID: conn.ID,
		AuthRevision:        conn.AuthRevision,
		IdentityVerified:    conn.IdentityVerified,
		AllowAutoTransfer:   conn.AllowAutoTransfer,
	}
	s.pruneSessionsLocked()
	s.sessions[ss.ID] = ss
	return clone(ss)
}

func (s *Service) pruneSessionsLocked() {
	for id, ss := range s.sessions {
		if time.Since(ss.CreatedAt) > 8*time.Hour {
			delete(s.sessions, id)
		}
	}
	if len(s.sessions) >= 120 {
		type entry struct {
			id string
			at time.Time
		}
		all := make([]entry, 0, len(s.sessions))
		for id, ss := range s.sessions {
			all = append(all, entry{id: id, at: ss.CreatedAt})
		}
		sort.Slice(all, func(i, j int) bool { return all[i].at.Before(all[j].at) })
		for i := 0; i < len(all)-64; i++ {
			delete(s.sessions, all[i].id)
		}
	}
}

// selectAccountConnection picks either the explicitly requested connection or
// the provider's single unambiguous default connection.
func (s *Service) selectAccountConnection(provider, requestedID string) (*model.AccountConnection, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if requestedID != "" {
		a := s.accounts[requestedID]
		if a == nil || a.Provider != provider {
			return nil, Fail("not_found", "所选网盘账号不存在")
		}
		return clone(a), nil
	}
	var candidates []*model.AccountConnection
	for _, a := range s.accounts {
		if a.Provider == provider && a.AuthMode == AuthModePersistent {
			if a.IsDefault {
				return clone(a), nil
			}
			candidates = append(candidates, a)
		}
	}
	if len(candidates) == 1 {
		return clone(candidates[0]), nil
	}
	if len(candidates) > 1 {
		return nil, Fail("account_selection_required", "检测到多个已连接账号，请先选择默认账号")
	}
	return nil, nil
}

// openAccountSession materializes a fresh live Session backed by a remembered
// AccountConnection.
func (s *Service) openAccountSession(ctx context.Context, provider, connID, sourceURL string) (*Session, *model.AccountConnection, error) {
	conn, err := s.selectAccountConnection(provider, connID)
	if err != nil || conn == nil {
		return nil, nil, err
	}
	creds, updatedConn, err := s.loadAccountCredentials(ctx, conn.ID)
	if err != nil {
		return nil, updatedConn, err
	}
	ss := s.buildSessionFromCredentials(creds, updatedConn, sourceURL)
	if ss == nil {
		return nil, updatedConn, LoginRequired(provider)
	}
	return ss, updatedConn, nil
}

func isExplicitAccountAuthError(err error) bool {
	var typed *Error
	if !errors.As(err, &typed) {
		return false
	}
	return typed.Code == "login_required" || typed.Code == "expired"
}

func isTransientAccountError(err error) bool {
	var typed *Error
	if !errors.As(err, &typed) {
		return false
	}
	return typed.Code == "network_error" || typed.Code == "rate_limited"
}

// VerifyAccountConnection checks a remembered account online with per-account
// singleflight deduplication and revision fencing. Transient network errors
// never revoke the connection.
func (s *Service) VerifyAccountConnection(ctx context.Context, ctl *controller.Controller, req *base.Request, id string) (*model.AccountConnection, error) {
	s.mu.Lock()
	if s.accountFlights == nil {
		s.accountFlights = map[string]*accountFlight{}
	}
	if existing := s.accountFlights[id]; existing != nil {
		s.mu.Unlock()
		select {
		case <-existing.done:
			return clone(existing.conn), existing.err
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	flight := &accountFlight{done: make(chan struct{})}
	s.accountFlights[id] = flight
	s.mu.Unlock()

	defer func() {
		s.mu.Lock()
		if s.accountFlights[id] == flight {
			delete(s.accountFlights, id)
		}
		s.mu.Unlock()
		close(flight.done)
	}()

	creds, conn, err := s.loadAccountCredentials(ctx, id)
	if err != nil {
		flight.conn, flight.err = conn, err
		return conn, err
	}
	p := s.providers[conn.Provider]
	verifier, ok := p.(AccountVerifier)
	if !ok {
		flight.conn, flight.err = conn, Fail("unsupported", "此网盘暂不支持在线账号验证")
		return conn, flight.err
	}
	expectedRev := conn.AuthRevision
	ss := s.buildSessionFromCredentials(creds, conn, "")
	if ss == nil {
		flight.conn, flight.err = conn, LoginRequired(conn.Provider)
		return conn, flight.err
	}
	if req == nil {
		req = &base.Request{}
	}
	client := s.newAPIClientForSession(ctl, req, p.Info(), ss)
	verified, verifyErr := verifier.VerifyAccount(ctx, client, ss)

	s.mu.Lock()
	defer s.mu.Unlock()
	current := s.accounts[id]
	if current == nil || current.AuthRevision != expectedRev {
		// Stale callback: account was removed or reconnected while verify ran.
		flight.conn, flight.err = clone(current), Fail("account_changed", "网盘账号授权已更新，请重新检查")
		return clone(current), flight.err
	}
	now := time.Now()
	if verifyErr != nil {
		var typed *Error
		errors.As(verifyErr, &typed)
		if isExplicitAccountAuthError(verifyErr) {
			current.Status = AccountStatusRevoked
			current.LastError = typed.Code
			current.UpdatedAt = now
			_ = s.persistLocked()
		} else if isTransientAccountError(verifyErr) && current.Status != AccountStatusPendingSave {
			current.Status = AccountStatusNeedsVerification
			current.LastError = typed.Code
			current.UpdatedAt = now
			_ = s.persistLocked()
		}
		flight.conn, flight.err = clone(current), verifyErr
		return clone(current), verifyErr
	}
	if current.IdentityVerified {
		if verified == nil || !verified.IdentityVerified || verified.AccountID == "" {
			current.Status = AccountStatusRevoked
			current.LastError = "account_identity_unverified"
			current.UpdatedAt = now
			_ = s.persistLocked()
			flight.conn, flight.err = clone(current), Fail("account_identity_unverified", "网盘未返回可验证的账号标识，请重新连接原账号")
			return clone(current), flight.err
		}
		if current.AccountID != verified.AccountID {
			current.Status = AccountStatusRevoked
			current.LastError = "account_mismatch"
			current.UpdatedAt = now
			_ = s.persistLocked()
			flight.conn, flight.err = clone(current), Fail("account_mismatch", "当前登录凭据对应的网盘账号已变化，请重新连接原账号")
			return clone(current), flight.err
		}
	}
	if verified != nil && verified.DisplayName != "" {
		current.DisplayName = verified.DisplayName
	}
	if current.Status != AccountStatusPendingSave {
		current.Status = AccountStatusActive
		current.LastError = ""
	}
	current.VerifiedAt = now
	current.UpdatedAt = now
	_ = s.persistLocked()
	flight.conn = clone(current)
	return clone(current), nil
}

// saveCapturedAccount verifies and persists a browser-captured account when
// RememberAccount or ReconnectAccountID was requested on a supported provider.
func (s *Service) saveCapturedAccount(ctx context.Context, ctl *controller.Controller, src model.Source, req model.BrowserRequest, ss *Session, reconnectRevision int64, captureCurrent func() bool) (*model.AccountConnection, error) {
	if !req.RememberAccount && req.ReconnectAccountID == "" {
		return nil, nil
	}
	p := s.providers[src.Provider]
	verifier, ok := p.(AccountVerifier)
	if !ok {
		if req.ReconnectAccountID != "" {
			return nil, Fail("unsupported", "此网盘不支持重新连接已保存的账号")
		}
		return nil, nil
	}
	store := s.secretStore()
	if store == nil {
		if req.ReconnectAccountID != "" {
			return nil, Fail("keychain_write_failed", "无法保存重新连接的账号凭据")
		}
		// Ephemeral/in-memory storage without a secret store keeps session-only mode.
		return nil, nil
	}
	s.mu.Lock()
	knownRevisions := make(map[string]int64)
	for id, a := range s.accounts {
		if a.Provider == src.Provider {
			knownRevisions[id] = a.AuthRevision
		}
	}
	s.mu.Unlock()
	if req.ReconnectAccountID != "" && (reconnectRevision == 0 || knownRevisions[req.ReconnectAccountID] != reconnectRevision) {
		return nil, Fail("account_changed", "网盘账号授权已更新，请重新发起连接")
	}
	verifyCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	client := NewAPIClient(ctl, &base.Request{URL: src.URL}, p.Info(), ss)
	verified, err := verifier.VerifyAccount(verifyCtx, client, ss)
	if err != nil {
		return nil, err
	}
	if verified == nil || !verified.SupportsPersist {
		if req.ReconnectAccountID != "" {
			return nil, Fail("account_identity_unverified", "网盘未返回可验证的账号标识，请重新连接原账号")
		}
		return nil, nil
	}

	identityVerified := verified.IdentityVerified && verified.AccountID != ""
	now := time.Now()
	s.mu.Lock()
	var existing *model.AccountConnection
	if req.ReconnectAccountID != "" {
		existing = s.accounts[req.ReconnectAccountID]
		if existing == nil || existing.Provider != src.Provider {
			s.mu.Unlock()
			return nil, Fail("not_found", "要重新连接的网盘账号不存在")
		}
		if !existing.IdentityVerified || existing.AccountID == "" || !identityVerified {
			s.mu.Unlock()
			return nil, Fail("account_identity_unverified", "无法核验浏览器登录属于原网盘账号，原连接及转存记录已保留")
		}
		if existing.AccountID != verified.AccountID {
			s.mu.Unlock()
			return nil, Fail("account_mismatch", "浏览器登录的不是原网盘账号，请切换到原账号后再重新连接")
		}
	} else if identityVerified {
		for _, a := range s.accounts {
			if a.Provider == src.Provider && a.IdentityVerified && a.AccountID == verified.AccountID {
				existing = a
				break
			}
		}
	}
	var connID, secretRef, oldSecretRef string
	var nextRev int64
	if existing != nil {
		if knownRevisions[existing.ID] != existing.AuthRevision {
			s.mu.Unlock()
			return nil, Fail("account_changed", "网盘账号授权已更新，请重新发起连接")
		}
		connID = existing.ID
		oldSecretRef = existing.SecretRef
		nextRev = existing.AuthRevision + 1
		secretRef = src.Provider + "-" + connID + "-r" + strconv.FormatInt(nextRev, 10) + "-" + randomID()[:16]
	} else {
		connID = randomID()[:24]
		secretRef = src.Provider + "-" + connID
		nextRev = 1
	}
	s.mu.Unlock()

	publicAccountID := ""
	credAccountID := ""
	if identityVerified {
		publicAccountID = verified.AccountID
		credAccountID = verified.AccountID
	} else {
		credAccountID = "local:" + connID
	}
	c := ss.Capture
	creds := filterReusableCredentials(src.Provider, p.Info(), c, credAccountID, nextRev)
	// Also absorb any cookies rotated during VerifyAccount itself.
	if client.Client != nil && client.Client.Jar != nil {
		for _, h := range append(append([]string{}, p.Info().Hosts...), p.Info().APIHosts...) {
			u := &urlWithHost{host: h}
			for _, jc := range client.Client.Jar.Cookies(u.URL()) {
				if jc.Name == "" || jc.Value == "" || !isRotatableAuthCookie(src.Provider, jc.Name) {
					continue
				}
				merged := false
				for i := range creds.Cookies {
					if creds.Cookies[i].Name == jc.Name {
						creds.Cookies[i].Value = jc.Value
						merged = true
						break
					}
				}
				if !merged {
					creds.Cookies = append(creds.Cookies, model.Cookie{
						Name: jc.Name, Value: jc.Value, Domain: h, Path: "/", Secure: true,
					})
				}
			}
		}
	}
	payload, err := json.Marshal(creds)
	if err != nil {
		return nil, err
	}
	if err := store.Put(ctx, secretRef, payload); err != nil {
		if errors.Is(err, ErrKeychainLocked) {
			return nil, Fail("keychain_locked", "macOS 钥匙串已锁定，无法记住此账号；请解锁钥匙串或改用“仅本次”")
		}
		return nil, Fail("keychain_write_failed", "保存账号凭据到钥匙串失败，请重试或改用“仅本次”")
	}
	committed := false
	defer func() {
		if committed {
			if oldSecretRef != "" {
				_ = store.Delete(context.Background(), oldSecretRef)
			}
		} else {
			_ = store.Delete(context.Background(), secretRef)
		}
	}()

	s.mu.Lock()
	defer s.mu.Unlock()
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	if !captureCurrent() {
		return nil, Fail("expired", "来源页面已变化，请重新同步")
	}
	var previous *model.AccountConnection
	if existing != nil {
		cur := s.accounts[connID]
		if cur == nil {
			return nil, Fail("not_found", "网盘账号连接已被移除")
		}
		if cur.AuthRevision != nextRev-1 || cur.SecretRef != oldSecretRef || !cur.IdentityVerified || cur.AccountID != verified.AccountID {
			return nil, Fail("account_changed", "网盘账号授权已更新，请重新发起连接")
		}
		previous = cur
		cur = clone(cur)
		cur.AuthRevision = nextRev
		if verified.DisplayName != "" {
			cur.DisplayName = verified.DisplayName
		}
		if c.Browser != "" {
			cur.PreferredBrowser = c.Browser
		}
		if req.AllowAutoTransfer {
			cur.AllowAutoTransfer = true
		}
		cur.VerifiedAt = now
		cur.UpdatedAt = now
		cur.SecretRef = secretRef
		cur.Status = AccountStatusActive
		cur.LastError = ""
		existing = cur
	} else {
		hasDefault := false
		for _, a := range s.accounts {
			if a.Provider == src.Provider {
				if identityVerified && a.IdentityVerified && a.AccountID == publicAccountID {
					return nil, Fail("account_changed", "网盘账号授权已更新，请重新发起连接")
				}
				hasDefault = hasDefault || a.IsDefault
			}
		}
		existing = &model.AccountConnection{
			Version:           accountConnectionVersion,
			ID:                connID,
			Provider:          src.Provider,
			AccountID:         publicAccountID,
			IdentityVerified:  identityVerified,
			DisplayName:       verified.DisplayName,
			AuthMode:          AuthModePersistent,
			AuthRevision:      nextRev,
			PreferredBrowser:  c.Browser,
			IsDefault:         !hasDefault,
			AllowAutoTransfer: req.AllowAutoTransfer,
			SecretRef:         secretRef,
			Status:            AccountStatusActive,
			VerifiedAt:        now,
			CreatedAt:         now,
			UpdatedAt:         now,
		}
	}
	s.accounts[connID] = existing
	if err := s.persistLocked(); err != nil {
		if previous == nil {
			delete(s.accounts, connID)
		} else {
			s.accounts[connID] = previous
		}
		return nil, err
	}
	committed = true
	s.credCache[connID] = creds
	ss.AccountConnectionID = existing.ID
	ss.AuthRevision = existing.AuthRevision
	ss.IdentityVerified = existing.IdentityVerified
	ss.AllowAutoTransfer = existing.AllowAutoTransfer
	ss.Capture.AccountID = credAccountID
	ss.Capture.Cookies = clone(creds.Cookies)
	return clone(existing), nil
}

// managedAccountSession reloads a persisted AccountConnection for task execution,
// completion, or cleanup. Under a managed RecoveryLease, only the explicit
// AccountConnectionID frozen on the task/batch/receipt is permitted and its
// equality tag must match the task's AccountID.
func (s *Service) managedAccountSession(ctx context.Context, e *model.ReqExtra, connID string, isCopy bool) (*Session, error) {
	if err := checkRecoveryContext(ctx); err != nil {
		return nil, err
	}
	if transfer.RecoveryLeaseFromContext(ctx) != nil && connID == "" {
		return nil, LoginRequired(e.Provider)
	}
	return s.accountSessionForTask(ctx, e, connID, isCopy)
}

// accountSessionForTask resolves credentials for a task or deferred batch after
// restart without silently switching accounts.
func (s *Service) accountSessionForTask(ctx context.Context, e *model.ReqExtra, connID string, isCopy bool) (*Session, error) {
	if e.AccountID == "" || (e.AccountConnectionID != "" && connID != e.AccountConnectionID) {
		return nil, LoginRequired(e.Provider)
	}
	if connID == "" {
		// An older task without a connection may only match a verified UID.
		s.mu.Lock()
		for _, a := range s.accounts {
			if a.Provider == e.Provider && a.IdentityVerified && a.AccountID == e.AccountID && a.Status != AccountStatusRevoked {
				connID = a.ID
				break
			}
		}
		s.mu.Unlock()
		if connID == "" {
			return nil, LoginRequired(e.Provider)
		}
	}
	ss, _, err := s.openAccountSession(ctx, e.Provider, connID, e.Source.URL)
	if err != nil {
		return nil, err
	}
	if ss.Capture.AccountID != e.AccountID || (isCopy && !ss.IdentityVerified) {
		return nil, LoginRequired(e.Provider)
	}
	return ss, nil
}

// sessionCurrentLocked rejects stale bound sessions even when the cookie or
// browser account tag happens to match a current connection.
func (s *Service) sessionCurrentLocked(ss *Session) bool {
	if ss == nil || time.Since(ss.CreatedAt) >= 8*time.Hour {
		return false
	}
	if ss.AccountConnectionID == "" {
		return true
	}
	conn := s.accounts[ss.AccountConnectionID]
	return conn != nil && conn.Provider == ss.Capture.Provider && conn.AuthRevision == ss.AuthRevision && conn.Status != AccountStatusRevoked &&
		(!conn.IdentityVerified || (ss.IdentityVerified && conn.AccountID != "" && ss.Capture.AccountID == conn.AccountID))
}

// canAutoTransferLocked requires recoverable ownership for Quark. Consent is
// checked by the operation separately.
func (s *Service) canAutoTransferLocked(ss *Session, connID, account string) bool {
	if !s.sessionCurrentLocked(ss) || account == "" || ss.Capture.AccountID != account || ss.AccountConnectionID != connID {
		return false
	}
	if ss.Capture.Provider != "quark" {
		return true
	}
	conn := s.accounts[connID]
	return conn != nil && conn.IdentityVerified && conn.AccountID == account && conn.Status == AccountStatusActive && conn.SecretRef != ""
}
