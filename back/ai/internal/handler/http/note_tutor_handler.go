package httpHandler

import (
	"crypto/subtle"
	"errors"
	"log"
	"math"
	"net/http"
	"strconv"
	"strings"
	"time"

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

// authorize: JWT de usuario + X-Internal-Key (solo Notes).
func (h *NoteTutorHandler) authorize(c *gin.Context) (string, bool) {
	userID, ok := middleware.GetUserID(c)
	if !ok {
		tutorError(c, http.StatusUnauthorized, "unauthorized", "user_id no encontrado en token")
		return "", false
	}
	key := strings.TrimSpace(c.GetHeader("X-Internal-Key"))
	if h.internalKey == "" || subtle.ConstantTimeCompare([]byte(key), []byte(h.internalKey)) != 1 {
		tutorError(c, http.StatusForbidden, "forbidden", "Endpoint interno")
		return "", false
	}
	return userID, true
}

func ceilSeconds(d time.Duration) int {
	if d <= 0 {
		return 0
	}
	return int(math.Ceil(d.Seconds()))
}

// Quota: GET /ai/note-tutor/quota. Cuota del tutor del usuario del JWT (nunca
// de otro usuario: no acepta identificadores). Solo lectura: no consume cupo.
func (h *NoteTutorHandler) Quota(c *gin.Context) {
	userID, ok := h.authorize(c)
	if !ok {
		return
	}
	st := h.limiter.Status(userID)
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, model.NoteTutorQuota{
		Limit:             st.Limit,
		Remaining:         st.Remaining,
		RetryAfterSeconds: ceilSeconds(st.RetryAfter),
		NextSlotSeconds:   ceilSeconds(st.NextSlot),
		WindowSeconds:     3600,
	})
}

func (h *NoteTutorHandler) Ask(c *gin.Context) {
	userID, ok := h.authorize(c)
	if !ok {
		return
	}

	maxBody := h.limits.MaxRequestBytes()
	if maxBody < maxNoteTutorBody {
		maxBody = maxNoteTutorBody
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxBody)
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
	// Una pregunta cuesta 1 unidad; si incluye adjuntos, 2. Las peticiones
	// inválidas (arriba) no consumen cupo.
	cost := prepared.QuotaCost()
	chargedAt, allowed := h.limiter.AllowN(userID, cost)
	if !allowed {
		st := h.limiter.Status(userID)
		secs := ceilSeconds(st.NextSlot)
		if secs < 1 {
			secs = 1
		}
		msg := "Alcanzaste el límite de " + strconv.Itoa(h.limiter.Limit()) + " preguntas por hora al tutor de IA"
		if st.Remaining > 0 {
			msg = "Esta pregunta usa adjuntos y necesita " + strconv.Itoa(cost) + " unidades; te quedan " + strconv.Itoa(st.Remaining)
		}
		c.Header("Retry-After", strconv.Itoa(secs))
		c.JSON(http.StatusTooManyRequests, gin.H{"error": gin.H{
			"code":                "rate_limit_exceeded",
			"message":             msg,
			"remaining":           st.Remaining,
			"required":            cost,
			"limit":               h.limiter.Limit(),
			"retry_after_seconds": secs,
		}})
		return
	}

	resp, err := h.svc.NoteTutor(c.Request.Context(), prepared)
	if err != nil {
		// Sin respuesta no hay consumo: se devuelven las unidades de ESTA
		// petición (los reintentos internos ante 503 no cobran de nuevo).
		h.limiter.RefundN(userID, chargedAt, cost)
		// Solo el log del servidor ve el detalle (sin secretos).
		log.Printf("tutor: note=%s turns=%d error=%v", prepared.NoteID, prepared.HistoryTurns(), err)
		switch {
		case errors.Is(err, service.ErrTutorRequestTooLarge):
			tutorError(c, http.StatusRequestEntityTooLarge, "attachments_too_large", "La solicitud supera el tamaño máximo que admite Gemini")
		case errors.Is(err, service.ErrTutorOverloaded):
			tutorError(c, http.StatusServiceUnavailable, "ai_overloaded", "Gemini está saturado en este momento")
		case errors.Is(err, service.ErrTutorCanceled):
			tutorError(c, http.StatusServiceUnavailable, "ai_canceled", "La consulta se canceló")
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
	resp.Limit = h.limiter.Limit()
	resp.QuotaCost = cost
	c.JSON(http.StatusOK, resp)
}
