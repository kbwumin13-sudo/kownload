package netdisk

import (
	"context"
	"errors"
	"strings"
	"sync"
)

var (
	ErrSecretNotFound    = errors.New("netdisk secret not found")
	ErrKeychainLocked    = errors.New("macOS keychain is locked")
	ErrSecretStoreClosed = errors.New("netdisk secret store unavailable")
)

// SecretStore persists small reusable account credentials outside the ordinary
// task database, keyed by an opaque reference scoped to a dataset and account.
type SecretStore interface {
	Put(ctx context.Context, ref string, payload []byte) error
	Get(ctx context.Context, ref string) ([]byte, error)
	Delete(ctx context.Context, ref string) error
}

// MemorySecretStore keeps secrets only in memory for unit tests and ephemeral
// storage domains.
type MemorySecretStore struct {
	mu      sync.Mutex
	items   map[string][]byte
	PutErr  error
	GetErr  error
	DelErr  error
}

func NewMemorySecretStore() *MemorySecretStore {
	return &MemorySecretStore{items: map[string][]byte{}}
}

func (m *MemorySecretStore) Put(_ context.Context, ref string, payload []byte) error {
	if strings.TrimSpace(ref) == "" {
		return errors.New("empty secret reference")
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.PutErr != nil {
		return m.PutErr
	}
	cp := make([]byte, len(payload))
	copy(cp, payload)
	m.items[ref] = cp
	return nil
}

func (m *MemorySecretStore) Get(_ context.Context, ref string) ([]byte, error) {
	if strings.TrimSpace(ref) == "" {
		return nil, ErrSecretNotFound
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.GetErr != nil {
		return nil, m.GetErr
	}
	raw, ok := m.items[ref]
	if !ok {
		return nil, ErrSecretNotFound
	}
	cp := make([]byte, len(raw))
	copy(cp, raw)
	return cp, nil
}

func (m *MemorySecretStore) Delete(_ context.Context, ref string) error {
	if strings.TrimSpace(ref) == "" {
		return nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.DelErr != nil {
		return m.DelErr
	}
	delete(m.items, ref)
	return nil
}
