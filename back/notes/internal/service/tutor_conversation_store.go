package service

import (
	"context"
	"sort"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/repository"
)

// TutorConversationStore persiste el historial del tutor de IA (5_4_3).
// Garantías que deben cumplir todas las implementaciones:
//   - SaveExchange guarda pregunta y respuesta de forma atómica;
//   - un request_id repetido (misma conversación, o misma primera pregunta de
//     una conversación nueva) devuelve repository.ErrTutorExchangeExists sin
//     duplicar nada;
//   - AcquireTurn/ReleaseTurn: una pregunta a la vez por conversación, entre
//     réplicas (lease con vencimiento);
//   - una cuenta en eliminación no puede escribir (ErrTutorConversationGone);
//   - Delete/DeleteByUser borran también los mensajes;
//   - los mensajes se devuelven en orden cronológico.
type TutorConversationStore interface {
	Create(ctx context.Context, userID, noteID, title string) (*model.TutorConversation, error)
	Get(ctx context.Context, id string) (*model.TutorConversation, error)
	ListByUserNote(ctx context.Context, userID, noteID string, after *model.TutorConversationKey, limit int) ([]*model.TutorConversation, error)
	MessagesBefore(ctx context.Context, conversationID string, beforeSeq int64, limit int) ([]*model.TutorMessage, error)
	RecentMessages(ctx context.Context, conversationID string, limit int) ([]*model.TutorMessage, error)
	AcquireTurn(ctx context.Context, conversationID, userID, noteID, token string, ttl time.Duration) (bool, error)
	ReleaseTurn(ctx context.Context, conversationID, token string) error
	FindExchange(ctx context.Context, userID, noteID, requestID string) (*model.TutorExchange, error)
	SaveExchange(ctx context.Context, in model.TutorExchangeInput) (*model.TutorExchange, error)
	Delete(ctx context.Context, userID, noteID, conversationID string) (bool, error)
	DeleteByUser(ctx context.Context, userID string) (int64, error)
}

// NewPGTutorConversationStore: almacén PostgreSQL (notes.ai_conversations).
func NewPGTutorConversationStore(pool *pgxpool.Pool) TutorConversationStore {
	return repository.NewTutorConversationRepository(pool)
}

type memoryTurn struct {
	token string
	until time.Time
}

type memoryConv struct {
	model.TutorConversation
	originRequestID string
}

// MemoryTutorConversationStore: implementación en memoria (pruebas y modo en
// memoria). Mismas garantías que la de PostgreSQL. Compartirla entre dos
// NoteTutorService simula dos réplicas sobre la misma base.
type MemoryTutorConversationStore struct {
	mu       sync.Mutex
	convs    map[string]*memoryConv
	messages map[string][]*model.TutorMessage
	turns    map[string]memoryTurn
	deleted  map[string]bool // cuentas en eliminación
	seq      int64
	clock    func() time.Time
	// FailSave fuerza un error al guardar (pruebas de fallos de persistencia).
	FailSave error
}

func NewMemoryTutorConversationStore() *MemoryTutorConversationStore {
	return &MemoryTutorConversationStore{
		convs:    map[string]*memoryConv{},
		messages: map[string][]*model.TutorMessage{},
		turns:    map[string]memoryTurn{},
		deleted:  map[string]bool{},
		clock:    time.Now,
	}
}

// SetClock reemplaza el reloj (solo pruebas).
func (m *MemoryTutorConversationStore) SetClock(clock func() time.Time) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.clock = clock
}

func (m *MemoryTutorConversationStore) view(c *memoryConv) *model.TutorConversation {
	cp := c.TutorConversation
	cp.MessageCount = len(m.messages[c.ID])
	return &cp
}

func copyMsg(msg *model.TutorMessage) *model.TutorMessage {
	cp := *msg
	cp.Attachments = append([]model.TutorAttachmentRecord(nil), msg.Attachments...)
	return &cp
}

func (m *MemoryTutorConversationStore) Create(ctx context.Context, userID, noteID, title string) (*model.TutorConversation, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.deleted[userID] {
		return nil, repository.ErrTutorConversationGone
	}
	now := m.clock()
	c := &memoryConv{TutorConversation: model.TutorConversation{ID: uuid.NewString(), UserID: userID, NoteID: noteID, Title: title, CreatedAt: now, UpdatedAt: now}}
	m.convs[c.ID] = c
	return m.view(c), nil
}

func (m *MemoryTutorConversationStore) Get(ctx context.Context, id string) (*model.TutorConversation, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	c, ok := m.convs[id]
	if !ok {
		return nil, nil
	}
	return m.view(c), nil
}

func keyBefore(c *model.TutorConversation, k *model.TutorConversationKey) bool {
	if !c.UpdatedAt.Equal(k.UpdatedAt) {
		return c.UpdatedAt.Before(k.UpdatedAt)
	}
	return c.ID < k.ID
}

func (m *MemoryTutorConversationStore) ListByUserNote(ctx context.Context, userID, noteID string, after *model.TutorConversationKey, limit int) ([]*model.TutorConversation, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := []*model.TutorConversation{}
	for _, c := range m.convs {
		if c.UserID == userID && c.NoteID == noteID && (after == nil || keyBefore(&c.TutorConversation, after)) {
			out = append(out, m.view(c))
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if !out[i].UpdatedAt.Equal(out[j].UpdatedAt) {
			return out[i].UpdatedAt.After(out[j].UpdatedAt)
		}
		return out[i].ID > out[j].ID
	})
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out, nil
}

func (m *MemoryTutorConversationStore) MessagesBefore(ctx context.Context, conversationID string, beforeSeq int64, limit int) ([]*model.TutorMessage, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var eligible []*model.TutorMessage
	for _, msg := range m.messages[conversationID] {
		if beforeSeq <= 0 || msg.Seq < beforeSeq {
			eligible = append(eligible, msg)
		}
	}
	if limit > 0 && len(eligible) > limit {
		eligible = eligible[len(eligible)-limit:]
	}
	out := make([]*model.TutorMessage, 0, len(eligible))
	for _, msg := range eligible {
		out = append(out, copyMsg(msg))
	}
	return out, nil
}

func (m *MemoryTutorConversationStore) RecentMessages(ctx context.Context, conversationID string, limit int) ([]*model.TutorMessage, error) {
	return m.MessagesBefore(ctx, conversationID, 0, limit)
}

func (m *MemoryTutorConversationStore) AcquireTurn(ctx context.Context, conversationID, userID, noteID, token string, ttl time.Duration) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	c, ok := m.convs[conversationID]
	if !ok || c.UserID != userID || c.NoteID != noteID {
		return false, repository.ErrTutorConversationGone
	}
	now := m.clock()
	if t, busy := m.turns[conversationID]; busy && t.until.After(now) {
		return false, nil
	}
	m.turns[conversationID] = memoryTurn{token: token, until: now.Add(ttl)}
	return true, nil
}

func (m *MemoryTutorConversationStore) ReleaseTurn(ctx context.Context, conversationID, token string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if t, ok := m.turns[conversationID]; ok && t.token == token {
		delete(m.turns, conversationID)
	}
	return nil
}

func (m *MemoryTutorConversationStore) FindExchange(ctx context.Context, userID, noteID, requestID string) (*model.TutorExchange, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for id, c := range m.convs {
		if c.UserID != userID || c.NoteID != noteID {
			continue
		}
		ex := &model.TutorExchange{}
		for _, msg := range m.messages[id] {
			if msg.RequestID != nil && *msg.RequestID == requestID {
				if msg.Role == model.TutorRoleUser {
					ex.Question = copyMsg(msg)
				} else {
					ex.Answer = copyMsg(msg)
				}
			}
		}
		if ex.Question != nil && ex.Answer != nil {
			ex.Conversation = m.view(c)
			return ex, nil
		}
	}
	return nil, nil
}

func (m *MemoryTutorConversationStore) SaveExchange(ctx context.Context, in model.TutorExchangeInput) (*model.TutorExchange, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.FailSave != nil {
		return nil, m.FailSave
	}
	if m.deleted[in.UserID] {
		return nil, repository.ErrTutorConversationGone
	}
	now := m.clock()
	var c *memoryConv
	if in.ConversationID == "" {
		if in.RequestID != "" {
			for _, existing := range m.convs {
				if existing.UserID == in.UserID && existing.NoteID == in.NoteID && existing.originRequestID == in.RequestID {
					return nil, repository.ErrTutorExchangeExists
				}
			}
		}
		c = &memoryConv{
			TutorConversation: model.TutorConversation{ID: uuid.NewString(), UserID: in.UserID, NoteID: in.NoteID, Title: in.Title, CreatedAt: now, UpdatedAt: now},
			originRequestID:   in.RequestID,
		}
	} else {
		existing, ok := m.convs[in.ConversationID]
		t, owned := m.turns[in.ConversationID]
		if !ok || existing.UserID != in.UserID || existing.NoteID != in.NoteID || !owned || t.token != in.LeaseToken {
			return nil, repository.ErrTutorConversationGone
		}
		c = existing
	}
	var reqID *string
	if in.RequestID != "" {
		r := in.RequestID
		reqID = &r
		for _, msg := range m.messages[c.ID] {
			if msg.RequestID != nil && *msg.RequestID == in.RequestID {
				return nil, repository.ErrTutorExchangeExists
			}
		}
	}
	asked := in.AskedAt
	if asked.IsZero() {
		asked = now
	}
	mk := func(role, content string, at time.Time) *model.TutorMessage {
		m.seq++
		return &model.TutorMessage{ID: uuid.NewString(), ConversationID: c.ID, Role: role, Content: content, CreatedAt: at, RequestID: reqID, Seq: m.seq}
	}
	q := mk(model.TutorRoleUser, in.Question, asked)
	a := mk(model.TutorRoleAssistant, in.Answer, now)
	a.Attachments = append([]model.TutorAttachmentRecord(nil), in.Attachments...)
	// Atómico: la conversación y ambos mensajes se publican juntos y el turno
	// se libera.
	m.convs[c.ID] = c
	c.UpdatedAt = now
	m.messages[c.ID] = append(m.messages[c.ID], q, a)
	delete(m.turns, c.ID)
	return &model.TutorExchange{Conversation: m.view(c), Question: copyMsg(q), Answer: copyMsg(a)}, nil
}

func (m *MemoryTutorConversationStore) Delete(ctx context.Context, userID, noteID, conversationID string) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	c, ok := m.convs[conversationID]
	if !ok || c.UserID != userID || c.NoteID != noteID {
		return false, nil
	}
	delete(m.convs, conversationID)
	delete(m.messages, conversationID) // cascada
	delete(m.turns, conversationID)
	return true, nil
}

// DeleteByUser borra todo el historial del usuario y, como en PostgreSQL
// (la cuenta figura en account_deletion_users), impide escrituras
// posteriores de esa cuenta.
func (m *MemoryTutorConversationStore) DeleteByUser(ctx context.Context, userID string) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.deleted[userID] = true
	var n int64
	for id, c := range m.convs {
		if c.UserID == userID {
			delete(m.convs, id)
			delete(m.messages, id)
			delete(m.turns, id)
			n++
		}
	}
	return n, nil
}

// DeleteByNote simula el ON DELETE CASCADE desde notes.notes (pruebas).
func (m *MemoryTutorConversationStore) DeleteByNote(noteID string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for id, c := range m.convs {
		if c.NoteID == noteID {
			delete(m.convs, id)
			delete(m.messages, id)
			delete(m.turns, id)
		}
	}
}

// MessageCount devuelve el total de mensajes guardados (pruebas).
func (m *MemoryTutorConversationStore) MessageCount() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	n := 0
	for _, msgs := range m.messages {
		n += len(msgs)
	}
	return n
}

// ConversationCount devuelve el total de conversaciones (pruebas).
func (m *MemoryTutorConversationStore) ConversationCount() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return len(m.convs)
}
