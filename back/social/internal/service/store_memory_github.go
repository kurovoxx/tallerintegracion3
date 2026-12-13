package service

import (
	"context"
	"sort"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/model"
)

// MemoryGitHubStore implementa GitHubStore en memoria para tests.
type MemoryGitHubStore struct {
	mu      sync.Mutex
	roles   map[string]map[string]string // group -> user -> role
	states  map[string]model.GitHubInstallState
	links   map[string]model.GitHubLink
	events  []model.GitHubEvent
	clock   time.Time
	counter int
}

func NewMemoryGitHubStore() *MemoryGitHubStore {
	return &MemoryGitHubStore{
		roles:  map[string]map[string]string{},
		states: map[string]model.GitHubInstallState{},
		links:  map[string]model.GitHubLink{},
		clock:  time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
	}
}

// AddGroup crea un grupo con un admin y miembros comunes.
func (m *MemoryGitHubStore) AddGroup(groupID, admin string, members ...string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	roles := map[string]string{admin: "admin"}
	for _, u := range members {
		roles[u] = "member"
	}
	m.roles[groupID] = roles
}

// Link devuelve la conexión guardada (para asserts).
func (m *MemoryGitHubStore) Link(groupID string) (model.GitHubLink, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l, ok := m.links[groupID]
	return l, ok
}

// StateCount devuelve cuántos states pendientes hay (para asserts).
func (m *MemoryGitHubStore) StateCount() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return len(m.states)
}

func (m *MemoryGitHubStore) GroupRole(_ context.Context, groupID, userID string) (bool, string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	roles, ok := m.roles[groupID]
	if !ok {
		return false, "", nil
	}
	return true, roles[userID], nil
}

func (m *MemoryGitHubStore) SaveInstallState(_ context.Context, st model.GitHubInstallState) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.states[st.State] = st
	return nil
}

func (m *MemoryGitHubStore) ConsumeInstallState(_ context.Context, state string, now time.Time) (model.GitHubInstallState, bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	st, ok := m.states[state]
	if !ok {
		return model.GitHubInstallState{}, false, nil
	}
	delete(m.states, state)
	if !now.Before(st.ExpiresAt) {
		return model.GitHubInstallState{}, false, nil
	}
	return st, true, nil
}

func (m *MemoryGitHubStore) GetGitHubLink(_ context.Context, groupID string) (model.GitHubLink, bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l, ok := m.links[groupID]
	return l, ok, nil
}

func (m *MemoryGitHubStore) UpsertGitHubLink(_ context.Context, link model.GitHubLink) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.links[link.GroupID] = link
	return nil
}

func (m *MemoryGitHubStore) DeleteGitHubLink(_ context.Context, groupID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.links, groupID)
	return nil
}

func (m *MemoryGitHubStore) DeleteLinksByInstallation(_ context.Context, installationID int64) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var n int64
	for gid, l := range m.links {
		if l.InstallationID == installationID {
			delete(m.links, gid)
			n++
		}
	}
	return n, nil
}

func (m *MemoryGitHubStore) ClearRepoForInstallation(_ context.Context, installationID int64, repoIDs []int64) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	removed := map[int64]bool{}
	for _, id := range repoIDs {
		removed[id] = true
	}
	for gid, l := range m.links {
		if l.InstallationID == installationID && removed[l.RepoID] {
			l.RepoID, l.RepoFullName, l.RepoHTMLURL, l.DefaultBranch = 0, "", "", ""
			m.links[gid] = l
		}
	}
	return nil
}

func (m *MemoryGitHubStore) GroupsForRepo(_ context.Context, repoID int64) ([]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []string
	for gid, l := range m.links {
		if l.RepoID == repoID && repoID != 0 {
			out = append(out, gid)
		}
	}
	sort.Strings(out)
	return out, nil
}

func (m *MemoryGitHubStore) InsertGitHubEvent(_ context.Context, ev model.GitHubEvent) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, e := range m.events {
		if e.GroupID == ev.GroupID && e.DeliveryID == ev.DeliveryID {
			return false, nil
		}
	}
	m.counter++
	ev.ID = uuid.NewString()
	ev.CreatedAt = m.clock.Add(time.Duration(m.counter) * time.Second)
	m.events = append(m.events, ev)
	return true, nil
}

func (m *MemoryGitHubStore) ListGitHubEvents(_ context.Context, groupID string, limit int) ([]model.GitHubEvent, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := []model.GitHubEvent{}
	for i := len(m.events) - 1; i >= 0 && len(out) < limit; i-- {
		if m.events[i].GroupID == groupID {
			out = append(out, m.events[i])
		}
	}
	return out, nil
}
