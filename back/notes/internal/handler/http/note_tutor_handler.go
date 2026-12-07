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
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/service"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

// NoteTutorHandler expone POST /notes/:id/ai/ask (5_4_3).
type NoteTutorHandler struct {
	svc *service.NoteTutorService
}

func NewNoteTutorHandler(svc *service.NoteTutorService) *NoteTutorHandler {
	return &NoteTutorHandler{svc: svc}
}

// noteTutorRequest es lo ÚNICO que acepta el endpoint: pregunta + historial.
// Campos desconocidos (p. ej. un "content" del apunte) se rechazan con 400:
// el contenido siempre se lee de Drive en el servidor.
type noteTutorRequest struct {
	Question string         `json:"question"`
	History  []aitutor.Turn `json:"history"`
}

func (h *NoteTutorHandler) Ask(c *gin.Context) {
	defer traceNotesOperation(c, "/notes/:id/ai/ask")()
	userID, ok := middleware.GetUserID(c)
	if !ok {
		respondNotesError(c, http.StatusUnauthorized, utils.ErrUnauthorized, utils.MessageForCode(utils.ErrUnauthorized))
		return
	}
	id := strings.ToLower(strings.TrimSpace(c.Param("id")))
	if !validateNoteID(c, id) {
		return
	}

	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 1048576)
	dec := json.NewDecoder(c.Request.Body)
	dec.DisallowUnknownFields()
	var req noteTutorRequest
	if err := dec.Decode(&req); err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			respondNotesError(c, http.StatusRequestEntityTooLarge, utils.ErrPayloadTooLarge, "La conversación es demasiado extensa")
			return
		}
		respondNotesError(c, http.StatusBadRequest, utils.ErrBadRequest, "Cuerpo inválido: se espera {question, history}")
		return
	}

	answer, err := h.svc.Ask(c.Request.Context(), userID, c.GetHeader("Authorization"), id, req.Question, req.History)
	if err != nil {
		var te *service.TutorError
		if errors.As(err, &te) {
			c.Set(notesErrorKey, err)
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
		// Errores de lectura del apunte: mismo catálogo que GET /notes/:id
		// (404 zero-knowledge, 410, 502 almacenamiento…).
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, answer)
}
