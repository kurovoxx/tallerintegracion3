package http

import (
	"net/http"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/service"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/utils"
)

type CalendarEventsHandler struct {
	svc *service.CalendarEventService
}

func NewCalendarEventsHandler(svc *service.CalendarEventService) *CalendarEventsHandler {
	return &CalendarEventsHandler{svc: svc}
}

type calendarEventRequest struct {
	Title       *string `json:"title"`
	Type        *string `json:"type"`
	EventDate   *string `json:"event_date"`
	Description *string `json:"description"`
}

func (r calendarEventRequest) input() service.CalendarEventInput {
	return service.CalendarEventInput{
		Title:       r.Title,
		Type:        r.Type,
		EventDate:   r.EventDate,
		Description: r.Description,
	}
}

func (h *CalendarEventsHandler) Create(c *gin.Context) {
	started := time.Now()
	userID, ok := requireUserID(c, "CreateCalendarEvent", started)
	if !ok {
		return
	}
	var req calendarEventRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		utils.RespondError(c, http.StatusBadRequest, utils.ErrBadRequest, "Request inválido")
		logAcademicOp(c, "CreateCalendarEvent", http.StatusBadRequest, userID, started, "code="+utils.ErrBadRequest)
		return
	}
	event, err := h.svc.Create(c.Request.Context(), userID, req.input())
	if err != nil {
		respondServiceError(c, "CreateCalendarEvent", userID, started, err)
		return
	}
	logAcademicOp(c, "CreateCalendarEvent", http.StatusCreated, userID, started, "")
	c.JSON(http.StatusCreated, event)
}

func (h *CalendarEventsHandler) List(c *gin.Context) {
	started := time.Now()
	userID, ok := requireUserID(c, "ListCalendarEvents", started)
	if !ok {
		return
	}
	events, err := h.svc.List(c.Request.Context(), userID, c.Query("from"))
	if err != nil {
		respondServiceError(c, "ListCalendarEvents", userID, started, err)
		return
	}
	logAcademicOp(c, "ListCalendarEvents", http.StatusOK, userID, started, "")
	c.JSON(http.StatusOK, gin.H{"items": events})
}

func (h *CalendarEventsHandler) Update(c *gin.Context) {
	started := time.Now()
	userID, ok := requireUserID(c, "UpdateCalendarEvent", started)
	if !ok {
		return
	}
	var req calendarEventRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		utils.RespondError(c, http.StatusBadRequest, utils.ErrBadRequest, "Request inválido")
		logAcademicOp(c, "UpdateCalendarEvent", http.StatusBadRequest, userID, started, "code="+utils.ErrBadRequest)
		return
	}
	event, err := h.svc.Update(c.Request.Context(), userID, c.Param("id"), req.input())
	if err != nil {
		respondServiceError(c, "UpdateCalendarEvent", userID, started, err)
		return
	}
	logAcademicOp(c, "UpdateCalendarEvent", http.StatusOK, userID, started, "")
	c.JSON(http.StatusOK, event)
}

func (h *CalendarEventsHandler) Delete(c *gin.Context) {
	started := time.Now()
	userID, ok := requireUserID(c, "DeleteCalendarEvent", started)
	if !ok {
		return
	}
	if err := h.svc.Delete(c.Request.Context(), userID, c.Param("id")); err != nil {
		respondServiceError(c, "DeleteCalendarEvent", userID, started, err)
		return
	}
	logAcademicOp(c, "DeleteCalendarEvent", http.StatusNoContent, userID, started, "")
	c.Status(http.StatusNoContent)
}
