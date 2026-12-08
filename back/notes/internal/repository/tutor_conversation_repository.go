package repository

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

// Historial persistente del tutor de IA (5_4_3; migración notes 008).

var (
	// ErrTutorConversationGone: la conversación ya no existe, no es del
	// usuario/apunte indicados, se perdió el turno, o la cuenta está en
	// eliminación.
	ErrTutorConversationGone = errors.New("tutor conversation gone")
	// ErrTutorExchangeExists: ya hay un intercambio (o una conversación
	// nueva) con ese request_id (reintento del cliente, quizá desde otra
	// réplica).
	ErrTutorExchangeExists = errors.New("tutor exchange already stored")
)

var tutorConversationSchema = []schemaRequirement{
	relationRequirement("notes.ai_conversations", "back/notes/db/migrations/008_ai_tutor_conversations.sql"),
	relationRequirement("notes.ai_messages", "back/notes/db/migrations/008_ai_tutor_conversations.sql"),
}

// VerifyTutorConversationSchema comprueba que la migración 008 esté aplicada.
// Sin ella el historial del tutor queda desactivado (503), sin afectar al
// resto de Notes.
func VerifyTutorConversationSchema(ctx context.Context, q SchemaQuerier) error {
	return verifySchema(ctx, q, "notes", tutorConversationSchema)
}

type TutorConversationRepository struct {
	pool *pgxpool.Pool
	// withAttachments: la columna ai_messages.attachments existe (migración
	// 010). Sin ella el historial funciona igual, sin estados de adjuntos.
	withAttachments bool
}

// EnableAttachmentMetadata activa la lectura/escritura de los estados de
// adjuntos (llamar solo tras verificar la migración 010).
func (r *TutorConversationRepository) EnableAttachmentMetadata() {
	r.withAttachments = true
}

func (r *TutorConversationRepository) messageColumns() string {
	if r.withAttachments {
		return tutorMessageColumns + ", attachments"
	}
	return tutorMessageColumns
}

func NewTutorConversationRepository(pool *pgxpool.Pool) *TutorConversationRepository {
	return &TutorConversationRepository{pool: pool}
}

const tutorConversationColumns = `c.id, c.user_id, c.note_id, c.title, c.created_at, c.updated_at,
	(SELECT count(*) FROM notes.ai_messages m WHERE m.conversation_id = c.id)`

func scanConversation(row pgx.Row) (*model.TutorConversation, error) {
	var c model.TutorConversation
	if err := row.Scan(&c.ID, &c.UserID, &c.NoteID, &c.Title, &c.CreatedAt, &c.UpdatedAt, &c.MessageCount); err != nil {
		return nil, err
	}
	return &c, nil
}

const tutorMessageColumns = `id, conversation_id, seq, role, content, request_id, created_at`

func (r *TutorConversationRepository) scanMessage(row pgx.Row) (*model.TutorMessage, error) {
	var m model.TutorMessage
	dest := []any{&m.ID, &m.ConversationID, &m.Seq, &m.Role, &m.Content, &m.RequestID, &m.CreatedAt}
	var raw []byte
	if r.withAttachments {
		dest = append(dest, &raw)
	}
	if err := row.Scan(dest...); err != nil {
		return nil, err
	}
	if len(raw) > 0 {
		if err := json.Unmarshal(raw, &m.Attachments); err != nil {
			return nil, fmt.Errorf("tutor message attachments: %w", err)
		}
	}
	return &m, nil
}

func (r *TutorConversationRepository) scanMessages(rows pgx.Rows) ([]*model.TutorMessage, error) {
	defer rows.Close()
	out := []*model.TutorMessage{}
	for rows.Next() {
		m, err := r.scanMessage(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, m)
	}
	return out, rows.Err()
}

// attachmentsJSON serializa SOLO metadatos (el tipo no tiene campos para
// contenido binario). Devuelve un string (o nil = NULL): Notes usa el
// protocolo simple de pgx (pooler de Supabase), que envía los []byte como
// bytea; un string llega como texto JSON válido.
func attachmentsJSON(recs []model.TutorAttachmentRecord) (any, error) {
	if len(recs) == 0 {
		return nil, nil
	}
	raw, err := json.Marshal(recs)
	if err != nil {
		return nil, err
	}
	return string(raw), nil
}

// userWriteGuard serializa las escrituras del tutor de un usuario con la
// limpieza de su cuenta (advisory lock compartido) y rechaza escribir si la
// cuenta está en eliminación. Debe ejecutarse dentro de la transacción.
func userWriteGuard(ctx context.Context, tx pgx.Tx, userID string) error {
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock_shared(hashtextextended('notes.ai_tutor:' || $1::text, 0))`, userID); err != nil {
		return fmt.Errorf("tutor user lock: %w", err)
	}
	var deleting bool
	if err := tx.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM notes.account_deletion_users WHERE user_id = $1::uuid)`, userID).Scan(&deleting); err != nil {
		return fmt.Errorf("tutor account deletion check: %w", err)
	}
	if deleting {
		return ErrTutorConversationGone
	}
	return nil
}

func (r *TutorConversationRepository) Create(ctx context.Context, userID, noteID, title string) (*model.TutorConversation, error) {
	tx, err := r.pool.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return nil, fmt.Errorf("begin create tutor conversation: %w", err)
	}
	defer tx.Rollback(ctx)
	if err := userWriteGuard(ctx, tx, userID); err != nil {
		return nil, err
	}
	c, err := scanConversation(tx.QueryRow(ctx, `
		WITH c AS (
			INSERT INTO notes.ai_conversations (user_id, note_id, title)
			VALUES ($1, $2, $3)
			RETURNING id, user_id, note_id, title, created_at, updated_at)
		SELECT c.id, c.user_id, c.note_id, c.title, c.created_at, c.updated_at, 0 FROM c`, userID, noteID, title))
	if err != nil {
		return nil, fmt.Errorf("create tutor conversation: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, fmt.Errorf("commit create tutor conversation: %w", err)
	}
	return c, nil
}

// Get devuelve la conversación o nil si no existe.
func (r *TutorConversationRepository) Get(ctx context.Context, id string) (*model.TutorConversation, error) {
	c, err := scanConversation(r.pool.QueryRow(ctx, `SELECT `+tutorConversationColumns+` FROM notes.ai_conversations c WHERE c.id = $1`, id))
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("get tutor conversation: %w", err)
	}
	return c, nil
}

// ListByUserNote: página de conversaciones del usuario en el apunte por
// última actividad (updated_at DESC, id DESC). after (opcional) es la última
// fila de la página anterior (keyset). Devuelve hasta limit filas.
func (r *TutorConversationRepository) ListByUserNote(ctx context.Context, userID, noteID string, after *model.TutorConversationKey, limit int) ([]*model.TutorConversation, error) {
	var (
		rows pgx.Rows
		err  error
	)
	if after == nil {
		rows, err = r.pool.Query(ctx, `
			SELECT `+tutorConversationColumns+`
			FROM notes.ai_conversations c
			WHERE c.user_id = $1 AND c.note_id = $2
			ORDER BY c.updated_at DESC, c.id DESC
			LIMIT $3`, userID, noteID, limit)
	} else {
		rows, err = r.pool.Query(ctx, `
			SELECT `+tutorConversationColumns+`
			FROM notes.ai_conversations c
			WHERE c.user_id = $1 AND c.note_id = $2 AND (c.updated_at, c.id) < ($3, $4::uuid)
			ORDER BY c.updated_at DESC, c.id DESC
			LIMIT $5`, userID, noteID, after.UpdatedAt, after.ID, limit)
	}
	if err != nil {
		return nil, fmt.Errorf("list tutor conversations: %w", err)
	}
	defer rows.Close()
	out := []*model.TutorConversation{}
	for rows.Next() {
		c, err := scanConversation(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

// MessagesBefore devuelve, en orden cronológico, los últimos limit mensajes
// con seq < beforeSeq (beforeSeq <= 0: los más recientes).
func (r *TutorConversationRepository) MessagesBefore(ctx context.Context, conversationID string, beforeSeq int64, limit int) ([]*model.TutorMessage, error) {
	if beforeSeq <= 0 {
		beforeSeq = 1<<62 - 1
	}
	rows, err := r.pool.Query(ctx, `SELECT `+r.messageColumns()+` FROM (
			SELECT `+r.messageColumns()+` FROM notes.ai_messages
			WHERE conversation_id = $1 AND seq < $2 ORDER BY seq DESC LIMIT $3) t
		ORDER BY seq ASC`, conversationID, beforeSeq, limit)
	if err != nil {
		return nil, fmt.Errorf("tutor messages page: %w", err)
	}
	return r.scanMessages(rows)
}

// RecentMessages devuelve los últimos limit mensajes en orden cronológico.
func (r *TutorConversationRepository) RecentMessages(ctx context.Context, conversationID string, limit int) ([]*model.TutorMessage, error) {
	return r.MessagesBefore(ctx, conversationID, 0, limit)
}

// AcquireTurn toma el turno de la conversación (lease entre réplicas) si
// está libre o vencido. (false, nil): otra pregunta está en curso;
// ErrTutorConversationGone: no existe o no es del usuario/apunte.
func (r *TutorConversationRepository) AcquireTurn(ctx context.Context, conversationID, userID, noteID, token string, ttl time.Duration) (bool, error) {
	tag, err := r.pool.Exec(ctx, `
		UPDATE notes.ai_conversations
		SET busy_until = now() + make_interval(secs => $5), busy_token = $4
		WHERE id = $1 AND user_id = $2 AND note_id = $3
		  AND (busy_until IS NULL OR busy_until < now())`,
		conversationID, userID, noteID, token, ttl.Seconds())
	if err != nil {
		return false, fmt.Errorf("acquire tutor turn: %w", err)
	}
	if tag.RowsAffected() == 1 {
		return true, nil
	}
	var exists bool
	if err := r.pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM notes.ai_conversations WHERE id = $1 AND user_id = $2 AND note_id = $3)`,
		conversationID, userID, noteID).Scan(&exists); err != nil {
		return false, fmt.Errorf("tutor turn check: %w", err)
	}
	if !exists {
		return false, ErrTutorConversationGone
	}
	return false, nil
}

// ReleaseTurn libera el turno si sigue siendo de token (no-op si no).
func (r *TutorConversationRepository) ReleaseTurn(ctx context.Context, conversationID, token string) error {
	_, err := r.pool.Exec(ctx, `UPDATE notes.ai_conversations SET busy_until = NULL, busy_token = NULL
		WHERE id = $1 AND busy_token = $2`, conversationID, token)
	if err != nil {
		return fmt.Errorf("release tutor turn: %w", err)
	}
	return nil
}

// FindExchange busca un intercambio ya guardado por request_id entre las
// conversaciones del usuario en el apunte. nil si no existe.
func (r *TutorConversationRepository) FindExchange(ctx context.Context, userID, noteID, requestID string) (*model.TutorExchange, error) {
	var convID string
	err := r.pool.QueryRow(ctx, `
		SELECT m.conversation_id FROM notes.ai_messages m
		JOIN notes.ai_conversations c ON c.id = m.conversation_id
		WHERE c.user_id = $1 AND c.note_id = $2 AND m.request_id = $3 AND m.role = 'user'
		LIMIT 1`, userID, noteID, requestID).Scan(&convID)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("find tutor exchange: %w", err)
	}
	conv, err := r.Get(ctx, convID)
	if err != nil || conv == nil {
		return nil, err
	}
	rows, err := r.pool.Query(ctx, `SELECT `+r.messageColumns()+` FROM notes.ai_messages
		WHERE conversation_id = $1 AND request_id = $2 ORDER BY seq ASC`, convID, requestID)
	if err != nil {
		return nil, fmt.Errorf("load tutor exchange: %w", err)
	}
	msgs, err := r.scanMessages(rows)
	if err != nil {
		return nil, err
	}
	ex := &model.TutorExchange{Conversation: conv}
	for _, m := range msgs {
		if m.Role == model.TutorRoleUser {
			ex.Question = m
		} else {
			ex.Answer = m
		}
	}
	if ex.Question == nil || ex.Answer == nil {
		return nil, nil // nunca se guarda una pregunta sin respuesta
	}
	return ex, nil
}

// SaveExchange guarda pregunta y respuesta en UNA transacción:
//   - conversación nueva: se crea con origin_request_id (único por
//     usuario/apunte → un reintento concurrente desde otra réplica no la
//     duplica);
//   - conversación existente: exige ser dueño del turno (in.LeaseToken) y lo
//     libera en la misma transacción.
//
// Siempre bajo el guard de usuario (bloqueo compartido + cuenta no en
// eliminación).
func (r *TutorConversationRepository) SaveExchange(ctx context.Context, in model.TutorExchangeInput) (*model.TutorExchange, error) {
	tx, err := r.pool.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return nil, fmt.Errorf("begin tutor exchange: %w", err)
	}
	defer tx.Rollback(ctx) // no-op tras Commit
	if err := userWriteGuard(ctx, tx, in.UserID); err != nil {
		return nil, err
	}

	var reqID any
	if in.RequestID != "" {
		reqID = in.RequestID
	}
	var conv *model.TutorConversation
	if in.ConversationID == "" {
		conv, err = scanConversation(tx.QueryRow(ctx, `
			WITH c AS (
				INSERT INTO notes.ai_conversations (user_id, note_id, title, origin_request_id)
				VALUES ($1, $2, $3, $4)
				RETURNING id, user_id, note_id, title, created_at, updated_at)
			SELECT c.id, c.user_id, c.note_id, c.title, c.created_at, c.updated_at, 0 FROM c`,
			in.UserID, in.NoteID, in.Title, reqID))
		if err != nil && isUniqueViolation(err) {
			return nil, ErrTutorExchangeExists
		}
	} else {
		conv, err = scanConversation(tx.QueryRow(ctx, `
			WITH c AS (
				UPDATE notes.ai_conversations
				SET updated_at = now(), busy_until = NULL, busy_token = NULL
				WHERE id = $1 AND user_id = $2 AND note_id = $3 AND busy_token = $4
				RETURNING id, user_id, note_id, title, created_at, updated_at)
			SELECT c.id, c.user_id, c.note_id, c.title, c.created_at, c.updated_at,
				(SELECT count(*) FROM notes.ai_messages m WHERE m.conversation_id = c.id) FROM c`,
			in.ConversationID, in.UserID, in.NoteID, in.LeaseToken))
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, ErrTutorConversationGone
		}
	}
	if err != nil {
		return nil, fmt.Errorf("tutor exchange conversation: %w", err)
	}

	insert := func(role, content string, at time.Time, recs []model.TutorAttachmentRecord) (*model.TutorMessage, error) {
		var row pgx.Row
		if r.withAttachments {
			raw, jerr := attachmentsJSON(recs)
			if jerr != nil {
				return nil, fmt.Errorf("tutor message attachments: %w", jerr)
			}
			row = tx.QueryRow(ctx, `
				INSERT INTO notes.ai_messages (conversation_id, role, content, request_id, created_at, attachments)
				VALUES ($1, $2, $3, $4, $5, $6)
				RETURNING `+r.messageColumns(), conv.ID, role, content, reqID, at, raw)
		} else {
			row = tx.QueryRow(ctx, `
				INSERT INTO notes.ai_messages (conversation_id, role, content, request_id, created_at)
				VALUES ($1, $2, $3, $4, $5)
				RETURNING `+r.messageColumns(), conv.ID, role, content, reqID, at)
		}
		m, err := r.scanMessage(row)
		if err != nil {
			if isUniqueViolation(err) {
				return nil, ErrTutorExchangeExists
			}
			return nil, fmt.Errorf("insert tutor message: %w", err)
		}
		return m, nil
	}
	asked := in.AskedAt
	if asked.IsZero() {
		asked = time.Now()
	}
	q, err := insert(model.TutorRoleUser, in.Question, asked, nil)
	if err != nil {
		return nil, err
	}
	a, err := insert(model.TutorRoleAssistant, in.Answer, time.Now(), in.Attachments)
	if err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, fmt.Errorf("commit tutor exchange: %w", err)
	}
	conv.MessageCount += 2
	return &model.TutorExchange{Conversation: conv, Question: q, Answer: a}, nil
}

// Delete borra la conversación del usuario en el apunte (y sus mensajes por
// cascada). Devuelve false si no existía o no era suya.
func (r *TutorConversationRepository) Delete(ctx context.Context, userID, noteID, conversationID string) (bool, error) {
	tag, err := r.pool.Exec(ctx, `DELETE FROM notes.ai_conversations WHERE id = $1 AND user_id = $2 AND note_id = $3`,
		conversationID, userID, noteID)
	if err != nil {
		return false, fmt.Errorf("delete tutor conversation: %w", err)
	}
	return tag.RowsAffected() > 0, nil
}

// DeleteByUser borra TODAS las conversaciones (y mensajes) del usuario, en
// todos los apuntes. Toma el advisory lock del usuario en modo exclusivo:
// espera a las escrituras del tutor en curso y, como la cuenta ya figura en
// notes.account_deletion_users, ninguna escritura posterior puede crear
// registros huérfanos. Idempotente.
func (r *TutorConversationRepository) DeleteByUser(ctx context.Context, userID string) (int64, error) {
	tx, err := r.pool.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return 0, fmt.Errorf("begin delete tutor conversations: %w", err)
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended('notes.ai_tutor:' || $1::text, 0))`, userID); err != nil {
		return 0, fmt.Errorf("tutor user lock: %w", err)
	}
	tag, err := tx.Exec(ctx, `DELETE FROM notes.ai_conversations WHERE user_id = $1`, userID)
	if err != nil {
		return 0, fmt.Errorf("delete tutor conversations by user: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return 0, fmt.Errorf("commit delete tutor conversations: %w", err)
	}
	return tag.RowsAffected(), nil
}
