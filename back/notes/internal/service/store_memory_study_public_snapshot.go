package service

import (
	"context"
	"sync"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

// MemoryPublicStudySnapshotStore replica notes.public_flashcard_snapshots
// para tests.
type MemoryPublicStudySnapshotStore struct {
	mu      sync.RWMutex
	byToken map[string]*model.PublicFlashcardSnapshot
}

func NewMemoryPublicStudySnapshotStore() *MemoryPublicStudySnapshotStore {
	return &MemoryPublicStudySnapshotStore{byToken: make(map[string]*model.PublicFlashcardSnapshot)}
}

func (m *MemoryPublicStudySnapshotStore) Create(_ context.Context, snapshot *model.PublicFlashcardSnapshot) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	cop := *snapshot
	cop.Cards = append([]model.PublicFlashcardCard(nil), snapshot.Cards...)
	m.byToken[snapshot.Token] = &cop
	return nil
}

func (m *MemoryPublicStudySnapshotStore) GetByToken(_ context.Context, token string) (*model.PublicFlashcardSnapshot, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	snapshot, ok := m.byToken[token]
	if !ok {
		return nil, nil
	}
	cop := *snapshot
	cop.Cards = append([]model.PublicFlashcardCard(nil), snapshot.Cards...)
	return &cop, nil
}
