package httpHandler

import (
	"crypto/subtle"
	"errors"
	"log"
	"math"
	"net/http"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/service"
)

// maxNoteTutorBody acota el cuerpo: 40 000 caracteres de apunte (hasta 4
// bytes cada uno) + historial + pregunta caben de sobra en 1 MiB.
const maxNoteTutorBody = 1 << 20

// NoteTutorHandler expone POST /ai/note-tutor (5_4_3).
//
// Seguridad:
//   - JWT de usuario (middleware del grupo /ai): identifica al estudiante; la
//     cuota se cuenta por ese user_id, nunca por un dato del cuerpo.
//   - X-Internal-Key: solo Notes (que validó permisos y leyó el apunte de
//     Drive) puede llamar. Así nadie puede usar el endpoint público como un
//     proxy genérico de Gemini enviando contenido arbitrario.
type NoteTutorHandler struct {
	svc         service.AIService
	limiter     *service.RateLimiter
	limits      service.NoteTutorLimits
	internalKey string
}

func NewNoteTutorHandler(svc service.AIService, limiter *service.RateLimiter, limits service.NoteTutorLimits, internalKey string) *NoteTutorHandler {
	return &NoteTutorHandler{svc: svc, limiter: limiter, limits: limits, internalKey: internalKey}
}

func tutorError(c *gin.Context, status int, code, message string) {
	c.JSON(status, gin.H{"error": gin.H{"code": code, "message": message}})
}

func (h *NoteTutorHandler) Ask(c *gin.Context) {
	userID, ok := middleware.GetUserID(c)
	if !ok {
		tutorError(c, http.StatusUnauthorized, "unauthorized", "user_id no encontrado en token")
		return
	}
	key := strings.TrimSpace(c.GetHeader("X-Internal-Key"))
	if h.internalKey == "" || subtle.ConstantTimeCompare([]byte(key), []byte(h.internalKey)) != 1 {
		tutorError(c, http.StatusForbidden, "forbidden", "Endpoint interno")
		return
	}

	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxNoteTutorBody)
	var req model.NoteTutorRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			tutorError(c, http.StatusRequestEntityTooLarge, "payload_too_large", "Petición demasiado grande")
			return
		}
		tutorError(c, http.StatusBadRequest, "invalid_body", "Cuerpo JSON inválido")
		return
	}
	prepared, err := service.PrepareNoteTutor(req, h.limits)
	if err != nil {
		var in *service.TutorInputError
		if errors.As(err, &in) {
			tutorError(c, http.StatusBadRequest, in.Code, in.Message)
			return
		}
		tutorError(c, http.StatusBadRequest, "invalid_body", "Petición inválida")
		return
	}

	// Cuota individual: limitador propio del tutor, por user_id del JWT.
	// Las peticiones inválidas (arriba) no consumen cupo.
	if !h.limiter.Allow(userID) {
		wait := h.limiter.RetryAfter(userID)
		secs := int(math.Ceil(wait.Seconds()))
		if secs < 1 {
			secs = 1
		}
		c.Header("Retry-After", strconv.Itoa(secs))
		c.JSON(http.StatusTooManyRequests, gin.H{"error": gin.H{
			"code":                "rate_limit_exceeded",
			"message":             "Alcanzaste el límite de " + strconv.Itoa(h.limiter.Limit()) + " preguntas por hora al tutor de IA",
			"remaining":           0,
			"retry_after_seconds": secs,
		}})
		return
	}

	resp, err := h.svc.NoteTutor(c.Request.Context(), prepared)
	if err != nil {
		// Solo el log del servidor ve el detalle (sin secretos).
		log.Printf("tutor: note=%s turns=%d error=%v", prepared.NoteID, prepared.HistoryTurns(), err)
		switch {
		case errors.Is(err, service.ErrTutorTimeout):
			tutorError(c, http.StatusGatewayTimeout, "ai_timeout", "El tutor de IA tardó demasiado en responder")
		case errors.Is(err, service.ErrTutorUnavailable):
			tutorError(c, http.StatusServiceUnavailable, "ai_unavailable", "El tutor de IA no está disponible en este momento")
		default:
			tutorError(c, http.StatusBadGateway, "ai_provider_error", "El tutor de IA no pudo generar una respuesta")
		}
		return
	}
	resp.Remaining = h.limiter.Remaining(userID)
	c.JSON(http.StatusOK, resp)
}
