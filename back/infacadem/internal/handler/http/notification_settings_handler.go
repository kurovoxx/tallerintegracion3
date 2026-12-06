package http

import (
	"net/http"
	"strconv"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/service"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/utils"
)

// NotificationSettingsHandler expone las preferencias de notificación
// académicas del usuario autenticado (5_4_4).
type NotificationSettingsHandler struct {
	svc *service.NotificationSettingsService
}

func NewNotificationSettingsHandler(svc *service.NotificationSettingsService) *NotificationSettingsHandler {
	return &NotificationSettingsHandler{svc: svc}
}

type notificationSettingsRequest struct {
	EvaluationEmailReminders *bool `json:"evaluation_email_reminders"`
}

// Get maneja GET /notification-settings/me → 200
// {evaluation_email_reminders}. Sin preferencia guardada: true.
func (h *NotificationSettingsHandler) Get(c *gin.Context) {
	started := time.Now()
	userID, ok := requireUserID(c, "GetNotificationSettings", started)
	if !ok {
		return
	}
	out, err := h.svc.Get(c.Request.Context(), userID)
	if err != nil {
		respondServiceError(c, "GetNotificationSettings", userID, started, err)
		return
	}
	logAcademicOp(c, "GetNotificationSettings", http.StatusOK, userID, started, "")
	c.JSON(http.StatusOK, out)
}

// Update maneja PATCH /notification-settings/me {evaluation_email_reminders:
// bool} → 200 con el estado resultante. Body sin campos o con tipos
// inválidos → 400 bad_request.
func (h *NotificationSettingsHandler) Update(c *gin.Context) {
	started := time.Now()
	userID, ok := requireUserID(c, "UpdateNotificationSettings", started)
	if !ok {
		return
	}
	var req notificationSettingsRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		utils.RespondError(c, http.StatusBadRequest, utils.ErrBadRequest, "Request inválido")
		logAcademicOp(c, "UpdateNotificationSettings", http.StatusBadRequest, userID, started, "code="+utils.ErrBadRequest)
		return
	}
	if req.EvaluationEmailReminders == nil {
		utils.RespondError(c, http.StatusBadRequest, utils.ErrBadRequest, "Nada que actualizar")
		logAcademicOp(c, "UpdateNotificationSettings", http.StatusBadRequest, userID, started, "code="+utils.ErrBadRequest)
		return
	}
	out, err := h.svc.Update(c.Request.Context(), userID, service.NotificationSettingsPatch{
		EvaluationEmailReminders: req.EvaluationEmailReminders,
	})
	if err != nil {
		respondServiceError(c, "UpdateNotificationSettings", userID, started, err)
		return
	}
	logAcademicOp(c, "UpdateNotificationSettings", http.StatusOK, userID, started, "evaluation_email_reminders="+strconv.FormatBool(out.EvaluationEmailReminders))
	c.JSON(http.StatusOK, out)
}
