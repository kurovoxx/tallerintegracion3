package http

import (
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/aitutor"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/service"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

// NoteTutorHandler expone el tutor de IA de un apunte (5_4_3):
//
//	POST   /notes/:id/ai/ask                                  pregunta (+ guarda el intercambio)
//	GET    /notes/:id/ai/conversations?cursor=&limit=          historial paginado del usuario en el apunte
//	POST   /notes/:id/ai/conversations                        conversación vacía
//	GET    /notes/:id/ai/conversations/:conversationId?before=&limit=  conversación + página de mensajes
//	DELETE /notes/:id/ai/conversations/:conversationId        eliminar conversación
//
// El usuario sale SIEMPRE del JWT (middleware), nunca del cuerpo.
type NoteTutorHandler struct {
	svc *service.NoteTutorService
}

func NewNoteTutorHandler(svc *service.NoteTutorService) *NoteTutorHandler {
	return &NoteTutorHandler{svc: svc}
}

// noteTutorRequest es lo ÚNICO que acepta /ai/ask. Campos desconocidos (p. ej.
// un "content" del apunte o un "user_id") se rechazan con 400: el contenido
// se lee de Drive y el historial de la base, en el servidor.
type noteTutorRequest struct {
	Question       string `json:"question"`
	ConversationID string `json:"conversation_id"`
	// History: aceptado por compatibilidad con clientes anteriores e
	// IGNORADO (el contexto sale del historial guardado de la conversación).
	History []aitutor.Turn `json:"history"`
	// AttachmentIDs: adjuntos elegidos por el usuario tras una aclaración.
	// Solo identificadores: Notes los valida contra los adjuntos reales del
	// apunte y descarga el contenido él mismo.
	AttachmentIDs []string `json:"attachment_ids"`
	// AttachmentsMode: "auto" (por defecto) o "text_only" (el usuario rechazó
	// enviar adjuntos a Gemini).
	AttachmentsMode string `json:"attachments_mode"`
}

// tutorUser obtiene el usuario autenticado y el id de apunte normalizado.
func tutorUser(c *gin.Context) (userID, noteID string, ok bool) {
	userID, ok = middleware.GetUserID(c)
	if !ok {
		respondNotesError(c, http.StatusUnauthorized, utils.ErrUnauthorized, utils.MessageForCode(utils.ErrUnauthorized))
		return "", "", false
	}
	noteID = strings.ToLower(strings.TrimSpace(c.Param("id")))
	if !validateNoteID(c, noteID) {
		return "", "", false
	}
	return userID, noteID, true
}

// respondTutorError: errores propios del tutor con su estado; el resto con
// el catálogo de Notes (404 zero-knowledge, 410, 502…).
func respondTutorError(c *gin.Context, err error) {
	var te *service.TutorError
	if errors.As(err, &te) {
		c.Set(notesErrorKey, err)
		if len(te.Details) > 0 {
			body := gin.H{"code": te.Code, "message": te.Message}
			for k, v := range te.Details {
				body[k] = v
			}
			c.JSON(te.Status, gin.H{"error": body})
			return
		}
		if te.RetryAfterSeconds > 0 {
			c.Header("Retry-After", strconv.Itoa(te.RetryAfterSeconds))
			c.JSON(te.Status, gin.H{"error": gin.H{
				"code":                te.Code,
				"message":             te.Message,
				"retry_after_seconds": te.RetryAfterSeconds,
			}})
			return
		}
		respondNotesError(c, te.Status, te.Code, te.Message)
		return
	}
	handleServiceError(c, err)
}

// tutorLimit lee ?limit= (opcional, entero positivo; el servicio lo acota).
func tutorLimit(c *gin.Context) (int, bool) {
	raw := strings.TrimSpace(c.Query("limit"))
	if raw == "" {
		return 0, true
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n <= 0 {
		respondNotesError(c, http.StatusBadRequest, utils.ErrBadRequest, "limit debe ser un entero positivo")
		return 0, false
	}
	return n, true
}

func (h *NoteTutorHandler) Ask(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/:id/ai/ask")()
	userID, noteID, ok := tutorUser(c)
	if !ok {
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 1048576)
	dec := json.NewDecoder(c.Request.Body)
	dec.DisallowUnknownFields()
	var req noteTutorRequest
	if err := dec.Decode(&req); err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			respondNotesError(c, http.StatusRequestEntityTooLarge, utils.ErrPayloadTooLarge, "La solicitud es demasiado extensa")
			return
		}
		respondNotesError(c, http.StatusBadRequest, utils.ErrBadRequest, "Cuerpo inválido: se espera {question, conversation_id}")
		return
	}
	mode := strings.TrimSpace(req.AttachmentsMode)
	if mode != "" && mode != "auto" && mode != "text_only" {
		respondNotesError(c, http.StatusBadRequest, utils.ErrBadRequest, "attachments_mode debe ser auto o text_only")
		return
	}
	if len(req.AttachmentIDs) > 50 {
		respondNotesError(c, http.StatusBadRequest, utils.ErrBadRequest, "Demasiados adjuntos elegidos")
		return
	}
	answer, err := h.svc.AskWith(c.Request.Context(), service.TutorAskInput{
		RequesterID: userID, AuthHeader: c.GetHeader("Authorization"), NoteID: noteID,
		Question: req.Question, ConversationID: req.ConversationID, RequestID: c.GetHeader("X-Idempotency-Key"),
		AttachmentIDs: req.AttachmentIDs, TextOnly: mode == "text_only",
	})
	if err != nil {
		respondTutorError(c, err)
		return
	}
	c.JSON(http.StatusOK, answer)
}

func (h *NoteTutorHandler) ListConversations(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/:id/ai/conversations")()
	userID, noteID, ok := tutorUser(c)
	if !ok {
		return
	}
	limit, ok := tutorLimit(c)
	if !ok {
		return
	}
	page, err := h.svc.ListConversations(c.Request.Context(), userID, noteID, c.Query("cursor"), limit)
	if err != nil {
		respondTutorError(c, err)
		return
	}
	c.JSON(http.StatusOK, page)
}

func (h *NoteTutorHandler) CreateConversation(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/:id/ai/conversations")()
	userID, noteID, ok := tutorUser(c)
	if !ok {
		return
	}
	conv, err := h.svc.CreateConversation(c.Request.Context(), userID, noteID)
	if err != nil {
		respondTutorError(c, err)
		return
	}
	c.JSON(http.StatusCreated, conv)
}

func (h *NoteTutorHandler) GetConversation(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/:id/ai/conversations/:conversationId")()
	userID, noteID, ok := tutorUser(c)
	if !ok {
		return
	}
	limit, ok := tutorLimit(c)
	if !ok {
		return
	}
	page, err := h.svc.GetConversation(c.Request.Context(), userID, noteID,
		strings.ToLower(strings.TrimSpace(c.Param("conversationId"))), c.Query("before"), limit)
	if err != nil {
		respondTutorError(c, err)
		return
	}
	if page.Messages == nil {
		page.Messages = []*model.TutorMessage{}
	}
	c.JSON(http.StatusOK, page)
}

func (h *NoteTutorHandler) DeleteConversation(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/:id/ai/conversations/:conversationId")()
	userID, noteID, ok := tutorUser(c)
	if !ok {
		return
	}
	if err := h.svc.DeleteConversation(c.Request.Context(), userID, noteID, strings.ToLower(strings.TrimSpace(c.Param("conversationId")))); err != nil {
		respondTutorError(c, err)
		return
	}
	c.Status(http.StatusNoContent)
}

// Quota: GET /notes/:id/ai/quota. Preguntas disponibles del usuario al tutor
// (límite por usuario y hora). No consume cupo ni llama a Gemini.
func (h *NoteTutorHandler) Quota(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/:id/ai/quota")()
	userID, noteID, ok := tutorUser(c)
	if !ok {
		return
	}
	q, err := h.svc.Quota(c.Request.Context(), userID, c.GetHeader("Authorization"), noteID)
	if err != nil {
		respondTutorError(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, q)
}

// PreviewAttachments: POST /notes/:id/ai/attachments/preview {question}.
// Qué adjuntos usaría la pregunta (sin descargarlos ni llamar a la IA ni
// consumir cuota), para pedir aclaración o consentimiento antes de enviar.
func (h *NoteTutorHandler) PreviewAttachments(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/:id/ai/attachments/preview")()
	userID, noteID, ok := tutorUser(c)
	if !ok {
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 64<<10)
	dec := json.NewDecoder(c.Request.Body)
	dec.DisallowUnknownFields()
	var req struct {
		Question string `json:"question"`
		// ConversationID (opcional): la selección usa su historial.
		ConversationID string `json:"conversation_id"`
	}
	if err := dec.Decode(&req); err != nil {
		respondNotesError(c, http.StatusBadRequest, utils.ErrBadRequest, "Cuerpo inválido: se espera {question, conversation_id}")
		return
	}
	preview, err := h.svc.PreviewAttachments(c.Request.Context(), userID, noteID, req.Question, req.ConversationID)
	if err != nil {
		respondTutorError(c, err)
		return
	}
	c.JSON(http.StatusOK, preview)
}

// Consentimiento de adjuntos (por usuario, no por apunte):
//
//	GET    /notes/ai/attachment-consent   estado
//	PUT    /notes/ai/attachment-consent   {version} aceptar el aviso mostrado
//	DELETE /notes/ai/attachment-consent   revocar
func (h *NoteTutorHandler) GetConsent(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/ai/attachment-consent")()
	userID, ok := middleware.GetUserID(c)
	if !ok {
		respondNotesError(c, http.StatusUnauthorized, utils.ErrUnauthorized, utils.MessageForCode(utils.ErrUnauthorized))
		return
	}
	v, err := h.svc.ConsentStatus(c.Request.Context(), userID)
	if err != nil {
		respondTutorError(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, v)
}

func (h *NoteTutorHandler) GrantConsent(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/ai/attachment-consent")()
	userID, ok := middleware.GetUserID(c)
	if !ok {
		respondNotesError(c, http.StatusUnauthorized, utils.ErrUnauthorized, utils.MessageForCode(utils.ErrUnauthorized))
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 4<<10)
	dec := json.NewDecoder(c.Request.Body)
	dec.DisallowUnknownFields()
	var req struct {
		Version string `json:"version"`
	}
	if err := dec.Decode(&req); err != nil || strings.TrimSpace(req.Version) == "" {
		respondNotesError(c, http.StatusBadRequest, utils.ErrBadRequest, "Cuerpo inválido: se espera {version}")
		return
	}
	v, err := h.svc.GrantConsent(c.Request.Context(), userID, req.Version)
	if err != nil {
		respondTutorError(c, err)
		return
	}
	c.JSON(http.StatusOK, v)
}

func (h *NoteTutorHandler) RevokeConsent(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/ai/attachment-consent")()
	userID, ok := middleware.GetUserID(c)
	if !ok {
		respondNotesError(c, http.StatusUnauthorized, utils.ErrUnauthorized, utils.MessageForCode(utils.ErrUnauthorized))
		return
	}
	v, err := h.svc.RevokeConsent(c.Request.Context(), userID)
	if err != nil {
		respondTutorError(c, err)
		return
	}
	c.JSON(http.StatusOK, v)
}

// AttachmentStatus: GET /notes/:id/ai/attachments/status. Cuántos adjuntos
// tiene el apunte y si el usuario ya autorizó su envío (para mostrar el
// consentimiento al abrir el tutor). Mismo 404 que el resto del tutor.
func (h *NoteTutorHandler) AttachmentStatus(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/:id/ai/attachments/status")()
	userID, noteID, ok := tutorUser(c)
	if !ok {
		return
	}
	st, err := h.svc.AttachmentStatus(c.Request.Context(), userID, noteID)
	if err != nil {
		respondTutorError(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, st)
}
