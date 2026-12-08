package service

import (
	"context"
	"sync"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

// MemoryPublicSnapshotStore replica notes.public_note_snapshots para tests.
type MemoryPublicSnapshotStore struct {
	mu      sync.RWMutex
	byToken map[string]*model.PublicNoteSnapshot
}

func NewMemoryPublicSnapshotStore() *MemoryPublicSnapshotStore {
	return &MemoryPublicSnapshotStore{byToken: make(map[string]*model.PublicNoteSnapshot)}
}

func (m *MemoryPublicSnapshotStore) Create(_ context.Context, snapshot *model.PublicNoteSnapshot) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	cop := *snapshot
	cop.Attachments = append([]model.PublicSnapshotAttachment(nil), snapshot.Attachments...)
	m.byToken[snapshot.Token] = &cop
	return nil
}

func (m *MemoryPublicSnapshotStore) GetByToken(_ context.Context, token string) (*model.PublicNoteSnapshot, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	snapshot, ok := m.byToken[token]
	if !ok {
		return nil, nil
	}
	cop := *snapshot
	cop.Attachments = append([]model.PublicSnapshotAttachment(nil), snapshot.Attachments...)
	return &cop, nil
}
