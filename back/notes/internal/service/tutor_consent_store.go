package service

import (
	"context"
	"sync"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/repository"
)

// TutorConsentStore persiste el consentimiento de adjuntos del Tutor IA.
type TutorConsentStore interface {
	Get(ctx context.Context, userID string) (*model.TutorAttachmentConsent, error)
	Grant(ctx context.Context, userID, version string) (*model.TutorAttachmentConsent, error)
	Revoke(ctx context.Context, userID string) error
	DeleteByUser(ctx context.Context, userID string) (int64, error)
}

func NewPGTutorConsentStore(pool *pgxpool.Pool) TutorConsentStore {
	return repository.NewTutorConsentRepository(pool)
}

// MemoryTutorConsentStore: implementación en memoria (pruebas y modo memoria).
type MemoryTutorConsentStore struct {
	mu      sync.Mutex
	rows    map[string]model.TutorAttachmentConsent
	deleted map[string]bool
}

func NewMemoryTutorConsentStore() *MemoryTutorConsentStore {
	return &MemoryTutorConsentStore{rows: map[string]model.TutorAttachmentConsent{}, deleted: map[string]bool{}}
}

func (m *MemoryTutorConsentStore) Get(_ context.Context, userID string) (*model.TutorAttachmentConsent, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	c, ok := m.rows[userID]
	if !ok {
		return nil, nil
	}
	return &c, nil
}

func (m *MemoryTutorConsentStore) Grant(_ context.Context, userID, version string) (*model.TutorAttachmentConsent, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.deleted[userID] {
		return nil, repository.ErrTutorConversationGone
	}
	c := model.TutorAttachmentConsent{UserID: userID, Version: version, GrantedAt: time.Now().UTC()}
	m.rows[userID] = c
	return &c, nil
}

func (m *MemoryTutorConsentStore) Revoke(_ context.Context, userID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if c, ok := m.rows[userID]; ok && c.RevokedAt == nil {
		now := time.Now().UTC()
		c.RevokedAt = &now
		m.rows[userID] = c
	}
	return nil
}

func (m *MemoryTutorConsentStore) DeleteByUser(_ context.Context, userID string) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.deleted[userID] = true
	if _, ok := m.rows[userID]; ok {
		delete(m.rows, userID)
		return 1, nil
	}
	return 0, nil
}
