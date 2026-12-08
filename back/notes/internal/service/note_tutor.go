package service

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"log"
	"math"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/aitutor"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

// Tutor de IA sobre un apunte (5_4_3).
//
// Notes es el responsable de los permisos: la lectura pasa por NoteService.Get
// (mismo hasReadAccess y mismo 404 zero-knowledge que GET /notes/:id) y el
// contenido es SIEMPRE el guardado en Drive; el cliente solo envía la
// pregunta y el historial temporal. Si Get falla, no se llama a la IA.
// Sin persistencia: nada de la conversación se guarda.

// NoteTutorLimits acota la petición antes de enviarla al servicio de IA.
type NoteTutorLimits struct {
	MaxContextChars      int
	MaxQuestionChars     int
	MaxHistoryTurns      int // intercambios pregunta + respuesta
	MaxUserMsgChars      int
	MaxAssistantMsgChars int
	// Adjuntos (tutor multimodal). Límites internos de Sigma Academy, no de
	// Google (Gemini admite hasta 100 MB por petición y 50 MB / 1 000 páginas
	// por PDF).
	MaxAttachments          int
	MaxAttachmentBytes      int
	MaxTotalAttachmentBytes int
	MaxPDFPages             int
	AttachmentFetchTimeout  time.Duration
	AttachmentCacheTTL      time.Duration
	AttachmentCacheBytes    int
}

// DefaultNoteTutorLimits son los valores aprobados para 5_4_3.
func DefaultNoteTutorLimits() NoteTutorLimits {
	return NoteTutorLimits{
		MaxContextChars:      40000,
		MaxQuestionChars:     2000,
		MaxHistoryTurns:      10,
		MaxUserMsgChars:      2000,
		MaxAssistantMsgChars: 8000,

		MaxAttachments:          10,
		MaxAttachmentBytes:      10 << 20,
		MaxTotalAttachmentBytes: 10 << 20,
		MaxPDFPages:             100,
		// Descarga de Drive acotada: el total (apunte ≤15 s + adjuntos + IA
		// ≤42 s) debe caber en el timeout del ingress (60 s) en el caso típico.
		AttachmentFetchTimeout: 12 * time.Second,
		AttachmentCacheTTL:     10 * time.Minute,
		AttachmentCacheBytes:   64 << 20,
	}
}

// TutorError es un error propio del tutor, con su estado HTTP.
type TutorError struct {
	Status            int
	Code              string
	Message           string
	RetryAfterSeconds int
	// Details: datos extra del error (candidatos a aclarar, versión del
	// consentimiento…); se añaden al objeto "error" de la respuesta.
	Details map[string]any
}

func (e *TutorError) Error() string { return e.Code + ": " + e.Message }

// NoteTutorAnswer es la respuesta de POST /notes/:id/ai/ask: la respuesta del
// tutor más el intercambio ya guardado en el historial.
type NoteTutorAnswer struct {
	NoteID            string `json:"note_id"`
	Answer            string `json:"answer"`
	Provider          string `json:"provider,omitempty"`
	ContextTruncated  bool   `json:"context_truncated"`
	ContextChars      int    `json:"context_chars"`
	ContextTotalChars int    `json:"context_total_chars"`
	HistoryTurnsUsed  int    `json:"history_turns_used"`
	AnswerTruncated   bool   `json:"answer_truncated"`
	// Remaining: preguntas restantes en la hora (ausente en una repetición
	// idempotente, que no llega a la IA).
	Remaining *int `json:"remaining,omitempty"`
	// Limit: preguntas por hora por usuario (junto a Remaining).
	Limit *int `json:"limit,omitempty"`
	// Attachments: adjuntos que la pregunta necesitaba y qué pasó con cada
	// uno (leído, no se pudo leer, demasiado grande…). Vacío si no usó
	// ninguno.
	Attachments []TutorAttachmentUse `json:"attachments,omitempty"`
	// AttachmentsNotUsed: adjuntos del apunte que no hacían falta.
	AttachmentsNotUsed int `json:"attachments_not_used,omitempty"`
	// QuotaCost: unidades de cuota consumidas (1, o 2 si se leyeron adjuntos).
	QuotaCost int `json:"quota_cost,omitempty"`
	// Conversation: conversación (nueva o existente) actualizada.
	Conversation     *model.TutorConversation `json:"conversation"`
	UserMessage      *model.TutorMessage      `json:"user_message"`
	AssistantMessage *model.TutorMessage      `json:"assistant_message"`
	// Replayed: el intercambio ya estaba guardado (reintento con la misma
	// X-Idempotency-Key); no se volvió a llamar a la IA.
	Replayed bool `json:"replayed"`
}

// Paginación del historial. Se conserva todo; estos topes solo acotan una
// página (el resto se pide con el cursor).
const (
	TutorConversationPageDefault = 20
	TutorConversationPageMax     = 50
	TutorMessagePageDefault      = 100
	TutorMessagePageMax          = 200
	// tutorTurnLease: duración del turno de una conversación entre réplicas.
	// Cubre la IA (≤ AI_TUTOR_TIMEOUT, 42 s) + guardado (10 s); solo vence si
	// una réplica muere a mitad de turno.
	tutorTurnLease       = 90 * time.Second
	tutorPersistTimeout  = 10 * time.Second
	tutorDefaultTitle    = "Nueva conversación"
	tutorTitleMaxRunes   = 60
	tutorRequestIDMaxLen = 128
)

// NoteTutorService orquesta permisos + contenido de Drive + servicio de IA +
// historial persistente.
type NoteTutorService struct {
	notes   *NoteService
	ai      aitutor.Client
	limits  NoteTutorLimits
	store   TutorConversationStore
	consent TutorConsentStore
	locks   *tutorLocks
	// attachmentCache: descargas recientes de Drive (solo memoria local).
	attachmentCache *tutorAttachmentCache
}

// NewNoteTutorService: ai nil = tutor no configurado (503 ai_unavailable).
// Sin SetConversationStore el historial no está disponible (503).
func NewNoteTutorService(notes *NoteService, ai aitutor.Client, limits NoteTutorLimits) *NoteTutorService {
	return &NoteTutorService{notes: notes, ai: ai, limits: limits, locks: newTutorLocks(),
		attachmentCache: newTutorAttachmentCache(limits.AttachmentCacheTTL, limits.AttachmentCacheBytes)}
}

// SetConsentStore activa la lectura de adjuntos (migración 010). Sin él, el
// tutor nunca envía adjuntos a Gemini. También lo registra en NoteService
// para borrarlo al eliminar la cuenta.
func (s *NoteTutorService) SetConsentStore(store TutorConsentStore) {
	s.consent = store
	if s.notes != nil {
		s.notes.SetTutorConsentStore(store)
	}
}

// SetTutorConsentStore registra el consentimiento de adjuntos para borrarlo
// en AccountDeletionCleanup.
func (s *NoteService) SetTutorConsentStore(store TutorConsentStore) {
	s.tutorConsent = store
}

// SetConversationStore activa el historial persistente y lo registra en
// NoteService para que la eliminación de cuenta lo borre.
func (s *NoteTutorService) SetConversationStore(store TutorConversationStore) {
	s.store = store
	if s.notes != nil {
		s.notes.SetTutorHistoryStore(store)
	}
}

// SetTutorHistoryStore registra el historial del tutor para borrarlo en
// AccountDeletionCleanup.
func (s *NoteService) SetTutorHistoryStore(store TutorConversationStore) {
	s.tutorHistory = store
}

func (s *NoteTutorService) historyStore() (TutorConversationStore, error) {
	if s == nil || s.store == nil {
		return nil, &TutorError{Status: 503, Code: utils.ErrAIHistoryUnavailable, Message: "El historial del tutor no está disponible en este momento"}
	}
	return s.store, nil
}

func errConversationNotFound() error {
	return &TutorError{Status: 404, Code: utils.ErrConversationNotFound, Message: "Conversación no encontrada"}
}

// CheckReadable aplica las mismas reglas de lectura que GET /notes/:id
// (autor, público, link, restricted + miembro) SIN descargar Drive. Sin
// acceso: el mismo 404 zero-knowledge; borrado: 410 para quien podía verlo.
func (s *NoteService) CheckReadable(ctx context.Context, requesterID, noteID string) error {
	if !utils.ValidateUUID(noteID) {
		return newServiceErrorMsg(utils.ErrNotFound, "nota no encontrada")
	}
	note, err := s.observedNotesGetByID(ctx, noteID)
	if err != nil {
		return ErrInternalDatabase
	}
	if note == nil {
		return s.missingNoteError(ctx, requesterID, noteID)
	}
	allowed, err := s.hasReadAccess(ctx, note, requesterID)
	if err != nil {
		return err
	}
	if !allowed {
		return notFoundNote()
	}
	return nil
}

// ownedConversation: la conversación existe, es del usuario y del apunte.
// Cualquier otro caso es el mismo 404 (no revela conversaciones ajenas).
func (s *NoteTutorService) ownedConversation(ctx context.Context, store TutorConversationStore, requesterID, noteID, conversationID string) (*model.TutorConversation, error) {
	if !utils.ValidateUUID(conversationID) {
		return nil, errConversationNotFound()
	}
	c, err := store.Get(ctx, conversationID)
	if err != nil {
		return nil, ErrInternalDatabase
	}
	if c == nil || c.UserID != requesterID || c.NoteID != noteID {
		return nil, errConversationNotFound()
	}
	return c, nil
}

// ListConversations: una página del historial del usuario en el apunte (última
// actividad primero). Requiere acceso de lectura vigente al apunte.
func (s *NoteTutorService) ListConversations(ctx context.Context, requesterID, noteID, cursor string, limit int) (*model.TutorConversationPage, error) {
	store, err := s.historyStore()
	if err != nil {
		return nil, err
	}
	if err := s.notes.CheckReadable(ctx, requesterID, noteID); err != nil {
		return nil, err
	}
	after, err := decodeConversationCursor(cursor)
	if err != nil {
		return nil, err
	}
	if limit <= 0 {
		limit = TutorConversationPageDefault
	}
	if limit > TutorConversationPageMax {
		limit = TutorConversationPageMax
	}
	list, err := store.ListByUserNote(ctx, requesterID, noteID, after, limit+1)
	if err != nil {
		return nil, ErrInternalDatabase
	}
	page := &model.TutorConversationPage{Conversations: list}
	if len(list) > limit {
		page.Conversations = list[:limit]
		last := page.Conversations[limit-1]
		page.NextCursor = encodeConversationCursor(last.UpdatedAt, last.ID)
	}
	return page, nil
}

// Cursores opacos (base64url). Conversaciones: posición keyset
// (updated_at, id). Mensajes: seq del mensaje más antiguo de la página.
func encodeConversationCursor(updatedAt time.Time, id string) string {
	return base64.RawURLEncoding.EncodeToString([]byte(strconv.FormatInt(updatedAt.UnixNano(), 10) + "|" + id))
}

func invalidCursor() error {
	return newServiceErrorMsg(utils.ErrBadRequest, "cursor inválido")
}

func decodeConversationCursor(cursor string) (*model.TutorConversationKey, error) {
	if cursor == "" {
		return nil, nil
	}
	raw, err := base64.RawURLEncoding.DecodeString(cursor)
	if err != nil {
		return nil, invalidCursor()
	}
	ns, id, ok := strings.Cut(string(raw), "|")
	n, perr := strconv.ParseInt(ns, 10, 64)
	if !ok || perr != nil || !utils.ValidateUUID(id) {
		return nil, invalidCursor()
	}
	return &model.TutorConversationKey{UpdatedAt: time.Unix(0, n).UTC(), ID: id}, nil
}

func encodeMessageCursor(seq int64) string {
	return base64.RawURLEncoding.EncodeToString([]byte("m" + strconv.FormatInt(seq, 10)))
}

func decodeMessageCursor(cursor string) (int64, error) {
	if cursor == "" {
		return 0, nil
	}
	raw, err := base64.RawURLEncoding.DecodeString(cursor)
	if err != nil || !strings.HasPrefix(string(raw), "m") {
		return 0, invalidCursor()
	}
	n, err := strconv.ParseInt(string(raw[1:]), 10, 64)
	if err != nil || n <= 0 {
		return 0, invalidCursor()
	}
	return n, nil
}

// CreateConversation crea una conversación vacía (el cliente puede, en
// cambio, crearla con su primera pregunta en Ask sin conversation_id).
func (s *NoteTutorService) CreateConversation(ctx context.Context, requesterID, noteID string) (*model.TutorConversation, error) {
	store, err := s.historyStore()
	if err != nil {
		return nil, err
	}
	if err := s.notes.CheckReadable(ctx, requesterID, noteID); err != nil {
		return nil, err
	}
	c, err := store.Create(ctx, requesterID, noteID, tutorDefaultTitle)
	if err != nil {
		return nil, ErrInternalDatabase
	}
	return c, nil
}

// GetConversation devuelve una página de mensajes de la conversación en
// orden cronológico: por defecto los más recientes; con beforeCursor, los
// anteriores. Nunca oculta mensajes: has_more_before indica si hay más
// antiguos. Vuelve a comprobar el acceso al apunte: una conversación guardada
// no da acceso a un apunte cuyo permiso se revocó.
func (s *NoteTutorService) GetConversation(ctx context.Context, requesterID, noteID, conversationID, beforeCursor string, limit int) (*model.TutorMessagePage, error) {
	store, err := s.historyStore()
	if err != nil {
		return nil, err
	}
	if err := s.notes.CheckReadable(ctx, requesterID, noteID); err != nil {
		return nil, err
	}
	c, err := s.ownedConversation(ctx, store, requesterID, noteID, conversationID)
	if err != nil {
		return nil, err
	}
	before, err := decodeMessageCursor(beforeCursor)
	if err != nil {
		return nil, err
	}
	if limit <= 0 {
		limit = TutorMessagePageDefault
	}
	if limit > TutorMessagePageMax {
		limit = TutorMessagePageMax
	}
	msgs, err := store.MessagesBefore(ctx, c.ID, before, limit+1)
	if err != nil {
		return nil, ErrInternalDatabase
	}
	page := &model.TutorMessagePage{Conversation: c, Messages: msgs}
	if len(msgs) > limit {
		page.Messages = msgs[1:] // se descarta el más antiguo (sobra)
		page.HasMoreBefore = true
		page.BeforeCursor = encodeMessageCursor(page.Messages[0].Seq)
	}
	return page, nil
}

// DeleteConversation borra una conversación propia (y sus mensajes). No
// exige acceso vigente al apunte: el usuario puede borrar lo suyo aunque le
// hayan revocado el apunte (no expone su contenido).
func (s *NoteTutorService) DeleteConversation(ctx context.Context, requesterID, noteID, conversationID string) error {
	store, err := s.historyStore()
	if err != nil {
		return err
	}
	if !utils.ValidateUUID(noteID) || !utils.ValidateUUID(conversationID) {
		return errConversationNotFound()
	}
	ok, err := store.Delete(ctx, requesterID, noteID, conversationID)
	if err != nil {
		return ErrInternalDatabase
	}
	if !ok {
		return errConversationNotFound()
	}
	return nil
}

// makeConversationTitle: título breve a partir de la primera pregunta (sin
// llamar a la IA). El contenido completo queda en el mensaje.
func makeConversationTitle(question string) string {
	t := strings.Join(strings.Fields(question), " ")
	if t == "" {
		return tutorDefaultTitle
	}
	if utf8.RuneCountInString(t) <= tutorTitleMaxRunes {
		return t
	}
	cut, _ := truncateRunes(t, tutorTitleMaxRunes)
	if idx := strings.LastIndex(cut, " "); idx >= len(cut)/2 {
		cut = cut[:idx]
	}
	return strings.TrimRight(cut, " ,.;:") + "…"
}

func validRequestID(id string) bool {
	if len(id) == 0 || len(id) > tutorRequestIDMaxLen {
		return false
	}
	for _, r := range id {
		if r < 0x21 || r > 0x7e {
			return false
		}
	}
	return true
}

func replayAnswer(noteID string, ex *model.TutorExchange) *NoteTutorAnswer {
	uses, notUsed, cost := splitAttachmentRecords(ex.Answer.Attachments)
	return &NoteTutorAnswer{
		NoteID:             noteID,
		Answer:             ex.Answer.Content,
		Conversation:       ex.Conversation,
		UserMessage:        ex.Question,
		AssistantMessage:   ex.Answer,
		Replayed:           true,
		Attachments:        uses,
		AttachmentsNotUsed: notUsed,
		QuotaCost:          cost,
	}
}

// splitAttachmentRecords separa los estados guardados en una respuesta: los
// adjuntos que la pregunta necesitaba, cuántos no hicieron falta y el coste
// que tuvo (2 si se leyó alguno). Sin estados guardados: coste desconocido.
func splitAttachmentRecords(recs []model.TutorAttachmentRecord) ([]TutorAttachmentUse, int, int) {
	var uses []TutorAttachmentUse
	notUsed, cost := 0, 0
	for _, r := range recs {
		if r.Status == AttachmentStatusNotNeeded {
			notUsed++
			continue
		}
		uses = append(uses, r)
		if r.Status == AttachmentStatusRead {
			cost = 2
		}
	}
	if len(recs) > 0 && cost == 0 {
		cost = 1
	}
	return uses, notUsed, cost
}

// usedAttachmentLabels: archivos que una respuesta guardada leyó.
func usedAttachmentLabels(recs []model.TutorAttachmentRecord) []string {
	var out []string
	for _, r := range recs {
		if r.Status == AttachmentStatusRead {
			out = append(out, r.Label+" «"+r.Name+"»")
		}
	}
	return out
}

// Ask responde una pregunta sobre el apunte noteID y guarda el intercambio.
//
//   - conversationID vacío: crea una conversación nueva con este primer
//     intercambio (título = primera pregunta). Si no, la conversación debe
//     ser del usuario y de este apunte.
//   - requestID (X-Idempotency-Key, opcional): un reintento con la misma clave
//     devuelve el intercambio ya guardado sin llamar otra vez a la IA.
//   - El historial que recibe la IA sale de la base (últimos intercambios de
//     ESA conversación), nunca del cliente.
//   - Pregunta y respuesta se guardan juntas y SOLO si la IA respondió: un
//     timeout/503/corte no deja una pregunta "respondida" a medias.
//   - La llamada a la IA y el guardado no se cancelan si el cliente se
//     desconecta (cerró la app): la respuesta queda en el historial.
//
// authHeader es el "Authorization: Bearer …" ya validado por el middleware;
// se reenvía para que el servicio de IA cuente la cuota de ESE usuario.
// TutorAskInput: una pregunta al tutor. AttachmentIDs (opcional) es la
// elección explícita del usuario tras una aclaración; Notes la valida contra
// los adjuntos reales del apunte. TextOnly: el usuario rechazó enviar
// adjuntos; se responde solo con el texto.
type TutorAskInput struct {
	RequesterID    string
	AuthHeader     string
	NoteID         string
	Question       string
	ConversationID string
	RequestID      string
	AttachmentIDs  []string
	TextOnly       bool
}

// Ask es AskWith sin opciones de adjuntos (selección automática).
func (s *NoteTutorService) Ask(ctx context.Context, requesterID, authHeader, noteID, question, conversationID, requestID string) (*NoteTutorAnswer, error) {
	return s.AskWith(ctx, TutorAskInput{RequesterID: requesterID, AuthHeader: authHeader, NoteID: noteID,
		Question: question, ConversationID: conversationID, RequestID: requestID})
}

func (s *NoteTutorService) AskWith(ctx context.Context, in TutorAskInput) (*NoteTutorAnswer, error) {
	requesterID, authHeader, noteID := in.RequesterID, in.AuthHeader, in.NoteID
	question, conversationID, requestID := in.Question, in.ConversationID, in.RequestID
	if s == nil || s.ai == nil {
		return nil, &TutorError{Status: 503, Code: utils.ErrAIUnavailable, Message: "El tutor de IA no está disponible en este momento"}
	}
	store, err := s.historyStore()
	if err != nil {
		return nil, err
	}
	question = strings.TrimSpace(question)
	if question == "" {
		return nil, &TutorError{Status: 400, Code: utils.ErrQuestionRequired, Message: "Escribe una pregunta"}
	}
	if utf8.RuneCountInString(question) > s.limits.MaxQuestionChars {
		return nil, &TutorError{Status: 400, Code: utils.ErrQuestionTooLong, Message: fmt.Sprintf("La pregunta supera los %d caracteres", s.limits.MaxQuestionChars)}
	}
	requestID = strings.TrimSpace(requestID)
	if requestID != "" && !validRequestID(requestID) {
		return nil, &TutorError{Status: 400, Code: utils.ErrInvalidRequestID, Message: "X-Idempotency-Key no válida"}
	}
	conversationID = strings.ToLower(strings.TrimSpace(conversationID))
	askedAt := time.Now()

	// 1. Acceso vigente al apunte (sin Drive). Sin acceso: 404 y la IA no
	// recibe ninguna llamada.
	if err := s.notes.CheckReadable(ctx, requesterID, noteID); err != nil {
		return nil, err
	}
	// 2. Conversación propia y de este apunte.
	var conv *model.TutorConversation
	if conversationID != "" {
		if conv, err = s.ownedConversation(ctx, store, requesterID, noteID, conversationID); err != nil {
			return nil, err
		}
	}
	// 3. Reintento idempotente: devolver lo ya guardado.
	replay := func() (*NoteTutorAnswer, error) {
		if requestID == "" {
			return nil, nil
		}
		ex, err := store.FindExchange(ctx, requesterID, noteID, requestID)
		if err != nil {
			return nil, ErrInternalDatabase
		}
		if ex == nil {
			return nil, nil
		}
		if (conv != nil && ex.Conversation.ID != conv.ID) || ex.Question.Content != question {
			return nil, &TutorError{Status: 409, Code: utils.ErrConflict, Message: "La clave de la solicitud ya se usó para otra pregunta"}
		}
		return replayAnswer(noteID, ex), nil
	}
	if ans, err := replay(); ans != nil || err != nil {
		return ans, err
	}
	// 4. Una pregunta a la vez por conversación, ENTRE RÉPLICAS: turno
	// (lease) en la fila de la conversación. Para la primera pregunta de una
	// conversación nueva, un bloqueo en proceso evita llamar dos veces a la IA
	// en la misma réplica; entre réplicas, el índice único de
	// origin_request_id impide duplicar la conversación.
	busy := &TutorError{Status: 409, Code: utils.ErrConversationBusy, Message: "El tutor todavía está respondiendo la pregunta anterior de esta conversación"}
	leaseToken := ""
	if conv != nil {
		leaseToken = uuid.NewString()
		got, err := store.AcquireTurn(ctx, conv.ID, requesterID, noteID, leaseToken, tutorTurnLease)
		if errors.Is(err, repository.ErrTutorConversationGone) {
			return nil, errConversationNotFound()
		}
		if err != nil {
			return nil, ErrInternalDatabase
		}
		if !got {
			return nil, busy
		}
		// Si no se llega a guardar, liberar el turno (SaveExchange lo libera
		// al guardar; ReleaseTurn es no-op si ya no es nuestro).
		defer func() {
			rctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
			defer cancel()
			_ = store.ReleaseTurn(rctx, conv.ID, leaseToken)
		}()
	} else {
		release, ok := s.locks.tryLock("new:" + requesterID + ":" + noteID + ":" + requestID)
		if !ok {
			return nil, busy
		}
		defer release()
	}
	if ans, err := replay(); ans != nil || err != nil {
		return ans, err
	}

	// 5. Permisos + contenido real (Drive), con las mismas reglas que GET.
	note, err := s.notes.Get(ctx, requesterID, noteID)
	if err != nil {
		return nil, err
	}
	content := ""
	if note.Content != nil {
		content = *note.Content
	}
	// 5b. Adjuntos del propio apunte (de la base, nunca del cliente).
	cands, err := s.noteAttachmentCandidates(ctx, note, content)
	if err != nil {
		return nil, err
	}
	if strings.TrimSpace(content) == "" && len(cands) == 0 {
		return nil, &TutorError{Status: 422, Code: utils.ErrNoteEmpty, Message: "El apunte no tiene contenido para consultar"}
	}
	// Historial de ESTA conversación (antes de decidir los adjuntos: la
	// selección es contextual y usa los estados guardados).
	var recent []*model.TutorMessage
	if conv != nil {
		if recent, err = store.RecentMessages(ctx, conv.ID, s.limits.MaxHistoryTurns*2); err != nil {
			return nil, ErrInternalDatabase
		}
	}
	plan, err := s.planTutorAttachments(ctx, requesterID, question, cands, in.AttachmentIDs, in.TextOnly,
		tutorSelectionContext{NoteText: content, Recent: recent})
	if err != nil {
		return nil, err
	}
	uses := plan.uses
	var attachments []aitutor.Attachment
	if len(plan.toFetch) > 0 {
		var fetched []TutorAttachmentUse
		attachments, fetched = s.collectTutorAttachments(context.WithoutCancel(ctx), requesterID, note, plan.toFetch)
		uses = append(uses, fetched...)
	}
	uses = orderAttachmentUses(uses, cands)
	manifest := tutorAttachmentManifest(cands, uses)

	content = replaceTutorAttachmentRefs(content, cands)
	if strings.TrimSpace(content) == "" {
		content = "(El apunte no tiene texto propio: su contenido está en los adjuntos.)"
	}
	total := utf8.RuneCountInString(content)
	sent, truncated := TruncateNoteContent(content, s.limits.MaxContextChars)

	// 6. Contexto: últimos intercambios guardados de ESTA conversación.
	var hist []aitutor.Turn
	if conv != nil {
		turns := make([]aitutor.Turn, 0, len(recent))
		for _, m := range recent {
			turns = append(turns, aitutor.Turn{Role: m.Role, Content: m.Content, UsedAttachments: usedAttachmentLabels(m.Attachments)})
		}
		if hist, err = s.normalizeHistory(turns); err != nil {
			return nil, err
		}
	}

	// 7. IA, sin cancelarse si el cliente se va (lo acota el timeout del
	// cliente HTTP hacia la IA, AI_TUTOR_TIMEOUT).
	workCtx := context.WithoutCancel(ctx)
	resp, err := s.ai.Ask(workCtx, authHeader, aitutor.Request{
		NoteID:             note.ID,
		NoteTitle:          note.Title,
		NoteContent:        sent,
		ContentTruncated:   truncated,
		ContentTotalChars:  total,
		History:            hist,
		Question:           question,
		Attachments:        attachments,
		AttachmentManifest: manifest,
	})
	if err != nil {
		return nil, translateTutorError(note.ID, err) // nada se guarda
	}

	// 8. Guardar pregunta + respuesta de forma atómica.
	saveCtx, cancel := context.WithTimeout(workCtx, tutorPersistTimeout)
	defer cancel()
	exIn := model.TutorExchangeInput{
		UserID:    requesterID,
		NoteID:    noteID,
		Title:     makeConversationTitle(question),
		Question:  question,
		Answer:    resp.Answer,
		RequestID: requestID,
		AskedAt:   askedAt,
	}
	if conv != nil {
		exIn.ConversationID = conv.ID
		exIn.LeaseToken = leaseToken
	}
	// Estados de los adjuntos (solo metadatos) guardados con la respuesta:
	// los necesarios y los que no hicieron falta, en el orden del apunte.
	exIn.Attachments = storedAttachmentRecords(cands, uses)
	ex, err := store.SaveExchange(saveCtx, exIn)
	switch {
	case errors.Is(err, repository.ErrTutorExchangeExists):
		if ans, rerr := replay(); ans != nil || rerr != nil {
			return ans, rerr
		}
		return nil, ErrInternalDatabase
	case errors.Is(err, repository.ErrTutorConversationGone):
		log.Printf("notes: tutor IA note=%s conversación borrada, turno perdido o cuenta en eliminación mientras se respondía", note.ID)
		return nil, errConversationNotFound()
	case err != nil:
		log.Printf("notes: tutor IA note=%s no se pudo guardar el intercambio: %v", note.ID, err)
		return nil, &TutorError{Status: 500, Code: utils.ErrAIHistorySaveFailed, Message: "La respuesta no se pudo guardar en el historial. Inténtalo de nuevo"}
	}
	quotaCost := resp.QuotaCost
	if quotaCost <= 0 {
		quotaCost = 1
		if len(attachments) > 0 {
			quotaCost = 2
		}
	}
	remaining := resp.Remaining
	var limit *int
	if resp.Limit > 0 {
		l := resp.Limit
		limit = &l
	}
	return &NoteTutorAnswer{
		NoteID:             note.ID,
		Answer:             resp.Answer,
		Provider:           resp.Provider,
		ContextTruncated:   resp.ContextTruncated || truncated,
		ContextChars:       resp.ContextChars,
		ContextTotalChars:  total,
		HistoryTurnsUsed:   resp.HistoryTurnsUsed,
		AnswerTruncated:    resp.AnswerTruncated,
		Remaining:          &remaining,
		Limit:              limit,
		Attachments:        uses,
		AttachmentsNotUsed: len(cands) - len(uses),
		QuotaCost:          quotaCost,
		Conversation:       ex.Conversation,
		UserMessage:        ex.Question,
		AssistantMessage:   ex.Answer,
	}, nil
}

// tutorLocks: exclusión por clave dentro del proceso, solo para la primera
// pregunta de una conversación nueva (atajo para no llamar dos veces a la IA
// en la misma réplica). La exclusión entre réplicas la dan el turno en la
// base (conversaciones existentes) y los índices únicos.
type tutorLocks struct {
	mu   sync.Mutex
	held map[string]struct{}
}

func newTutorLocks() *tutorLocks { return &tutorLocks{held: map[string]struct{}{}} }

func (l *tutorLocks) tryLock(key string) (func(), bool) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if _, busy := l.held[key]; busy {
		return nil, false
	}
	l.held[key] = struct{}{}
	return func() {
		l.mu.Lock()
		delete(l.held, key)
		l.mu.Unlock()
	}, true
}

func translateTutorError(noteID string, err error) error {
	var ae *aitutor.Error
	if !errors.As(err, &ae) {
		log.Printf("notes: tutor IA note=%s error inesperado: %v", noteID, err)
		return &TutorError{Status: 503, Code: utils.ErrAIUnavailable, Message: "El tutor de IA no está disponible en este momento"}
	}
	log.Printf("notes: tutor IA note=%s %v", noteID, ae)
	switch ae.Kind {
	case aitutor.KindRateLimited:
		msg := "Alcanzaste el límite de preguntas por hora al tutor de IA"
		if ae.Required > 1 && ae.Remaining > 0 {
			msg = fmt.Sprintf("Esta pregunta usa adjuntos y necesita %d unidades de cuota; te queda %d. Puedes preguntar solo sobre el texto", ae.Required, ae.Remaining)
		}
		if ae.RetryAfterSeconds > 0 {
			msg += fmt.Sprintf(". Podrás volver a preguntar en %d min", int(math.Ceil(float64(ae.RetryAfterSeconds)/60)))
		}
		return &TutorError{Status: 429, Code: utils.ErrRateLimited, Message: msg, RetryAfterSeconds: ae.RetryAfterSeconds}
	case aitutor.KindTimeout:
		return &TutorError{Status: 504, Code: utils.ErrAITimeout, Message: "El tutor de IA tardó demasiado en responder"}
	case aitutor.KindUnavailable:
		// Gemini respondió 503 por alta demanda: distinto de un timeout o de
		// un servicio caído, para que el cliente lo explique.
		if ae.Code == utils.ErrAIOverloaded {
			return &TutorError{Status: 503, Code: utils.ErrAIOverloaded, Message: "Gemini está saturado en este momento"}
		}
		return &TutorError{Status: 503, Code: utils.ErrAIUnavailable, Message: "El tutor de IA no está disponible en este momento"}
	case aitutor.KindProvider:
		return &TutorError{Status: 502, Code: utils.ErrAIProvider, Message: "El tutor de IA no pudo generar una respuesta"}
	case aitutor.KindInvalid:
		if ae.Code == utils.ErrQuestionRequired || ae.Code == utils.ErrQuestionTooLong {
			return &TutorError{Status: 400, Code: ae.Code, Message: ae.Message}
		}
		return &TutorError{Status: 502, Code: utils.ErrAIProvider, Message: "El tutor de IA no pudo generar una respuesta"}
	default:
		return &TutorError{Status: 503, Code: utils.ErrAIUnavailable, Message: "El tutor de IA no está disponible en este momento"}
	}
}

// normalizeHistory valida roles y acota el historial: últimos MaxHistoryTurns
// intercambios, mensajes vacíos fuera, cada mensaje con su tope.
func (s *NoteTutorService) normalizeHistory(in []aitutor.Turn) ([]aitutor.Turn, error) {
	if max := s.limits.MaxHistoryTurns * 2 * 4; len(in) > max {
		in = in[len(in)-max:]
	}
	out := make([]aitutor.Turn, 0, len(in))
	for _, t := range in {
		role := strings.ToLower(strings.TrimSpace(t.Role))
		if role != "user" && role != "assistant" {
			return nil, &TutorError{Status: 400, Code: utils.ErrInvalidHistory, Message: "El historial de la conversación no es válido"}
		}
		text := strings.TrimSpace(t.Content)
		if text == "" {
			continue
		}
		limit := s.limits.MaxUserMsgChars
		if role == "assistant" {
			limit = s.limits.MaxAssistantMsgChars
		}
		if cut, truncated := truncateRunes(text, limit); truncated {
			text = cut + "…"
		}
		turn := aitutor.Turn{Role: role, Content: text}
		if role == "assistant" {
			turn.UsedAttachments = t.UsedAttachments
		}
		out = append(out, turn)
	}
	if max := s.limits.MaxHistoryTurns * 2; len(out) > max {
		out = out[len(out)-max:]
	}
	return out, nil
}

// TruncateNoteContent recorta el apunte a max caracteres sin partir runas,
// preferentemente en un salto de línea, cerrando un bloque de código o de
// LaTeX que hubiera quedado abierto. Copia idéntica de
// back/ai/internal/service/note_tutor.go (los módulos Go no se importan entre
// sí): mantener ambas iguales.
func TruncateNoteContent(content string, max int) (string, bool) {
	cut, truncated := truncateRunes(content, max)
	if !truncated {
		return content, false
	}
	// Cortar en el último salto de línea si cae en el último 10 %.
	if idx := strings.LastIndex(cut, "\n"); idx > 0 && idx >= len(cut)*9/10 {
		cut = cut[:idx]
	}
	if strings.Count(cut, "```")%2 == 1 {
		cut += "\n```"
	}
	if strings.Count(cut, "$$")%2 == 1 {
		cut += "$$"
	}
	return cut, true
}

// truncateRunes corta s a max runas (no bytes).
func truncateRunes(s string, max int) (string, bool) {
	if max <= 0 || utf8.RuneCountInString(s) <= max {
		return s, false
	}
	i := 0
	for pos := range s {
		if i == max {
			return s[:pos], true
		}
		i++
	}
	return s, false
}

// Quota devuelve la cuota del tutor del usuario (por usuario y hora, no por
// conversación) consultando al servicio de IA con el JWT del propio usuario:
// nunca la de otro. Exige acceso vigente al apunte desde el que se consulta
// (mismo 404 zero-knowledge que el resto del tutor). No consume cupo.
func (s *NoteTutorService) Quota(ctx context.Context, requesterID, authHeader, noteID string) (*aitutor.Quota, error) {
	if s == nil || s.notes == nil {
		return nil, &TutorError{Status: 503, Code: utils.ErrAIUnavailable, Message: "El tutor de IA no está disponible en este momento"}
	}
	if err := s.notes.CheckReadable(ctx, requesterID, noteID); err != nil {
		return nil, err
	}
	qc, ok := s.ai.(aitutor.QuotaClient)
	if s.ai == nil || !ok {
		return nil, &TutorError{Status: 503, Code: utils.ErrAIUnavailable, Message: "No se pudo consultar la cuota del tutor"}
	}
	qctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	q, err := qc.Quota(qctx, authHeader)
	if err != nil {
		log.Printf("notes: tutor IA cuota no disponible: %v", err)
		return nil, &TutorError{Status: 503, Code: utils.ErrAIUnavailable, Message: "No se pudo consultar la cuota del tutor"}
	}
	return q, nil
}
