package http

import (
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/service"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

type StudyHandler struct {
	svc *service.StudyService
}

func NewStudyHandler(svc *service.StudyService) *StudyHandler {
	return &StudyHandler{svc: svc}
}

const studyJSONLimit = 2 * 1024 * 1024

func (h *StudyHandler) bindJSON(c *gin.Context, dst any, fallback string) bool {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, studyJSONLimit)
	if err := c.ShouldBindJSON(dst); err != nil {
		if isPayloadTooLarge(err) {
			respondNotesError(c, http.StatusRequestEntityTooLarge, utils.ErrFileTooLarge, utils.MessageForCode(utils.ErrFileTooLarge))
		} else {
			respondNotesError(c, http.StatusBadRequest, utils.ErrBadRequest, fallback)
		}
		return false
	}
	return true
}

func studyUserID(c *gin.Context) (string, bool) {
	userID, ok := middleware.GetUserID(c)
	if !ok {
		respondNotesError(c, http.StatusUnauthorized, utils.ErrUnauthorized, utils.MessageForCode(utils.ErrUnauthorized))
		return "", false
	}
	return userID, true
}

// ------------------------------- Timers -------------------------------

func (h *StudyHandler) ListTimers(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	timers, err := h.svc.ListTimers(c.Request.Context(), userID)
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"timers": timers})
}

type studyTimerRequest struct {
	Name         string `json:"name" binding:"required,max=120"`
	FocusMinutes int    `json:"focus_minutes" binding:"required,min=1,max=720"`
	BreakMinutes int    `json:"break_minutes" binding:"min=0,max=180"`
}

func (h *StudyHandler) CreateTimer(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	var req studyTimerRequest
	if !h.bindJSON(c, &req, "Request inválido") {
		return
	}
	timer, err := h.svc.CreateTimer(c.Request.Context(), userID, req.Name, req.FocusMinutes, req.BreakMinutes)
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusCreated, timer)
}

func (h *StudyHandler) UpdateTimer(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	var req studyTimerRequest
	if !h.bindJSON(c, &req, "Request inválido") {
		return
	}
	timer, err := h.svc.UpdateTimer(c.Request.Context(), userID, c.Param("id"), req.Name, req.FocusMinutes, req.BreakMinutes)
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, timer)
}

func (h *StudyHandler) DeleteTimer(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	if err := h.svc.DeleteTimer(c.Request.Context(), userID, c.Param("id")); err != nil {
		handleServiceError(c, err)
		return
	}
	c.Status(http.StatusNoContent)
}

// ------------------------------- Sets -------------------------------

type studySetRequest struct {
	Name      string                 `json:"name" binding:"required,max=120"`
	SubjectID *string                `json:"subject_id"`
	Cards     []model.StudyCardInput `json:"cards"`
}

func (h *StudyHandler) ListSets(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	sets, err := h.svc.ListSets(c.Request.Context(), userID, c.Query("subject_id"), c.Query("q"))
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"sets": sets})
}

func (h *StudyHandler) CreateSet(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	var req studySetRequest
	if !h.bindJSON(c, &req, "Request inválido") {
		return
	}
	set, err := h.svc.CreateSet(c.Request.Context(), userID, req.Name, req.SubjectID, req.Cards)
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusCreated, set)
}

func (h *StudyHandler) GetSet(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	set, err := h.svc.GetSet(c.Request.Context(), userID, c.Param("id"))
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, set)
}

func (h *StudyHandler) UpdateSet(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	var req studySetRequest
	if !h.bindJSON(c, &req, "Request inválido") {
		return
	}
	set, err := h.svc.UpdateSet(c.Request.Context(), userID, c.Param("id"), req.Name, req.SubjectID, req.Cards)
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, set)
}

func (h *StudyHandler) DeleteSet(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	if err := h.svc.DeleteSet(c.Request.Context(), userID, c.Param("id")); err != nil {
		handleServiceError(c, err)
		return
	}
	c.Status(http.StatusNoContent)
}

// POST /study/sets/{id}/share-link
// Crea un enlace público inmutable para un set de flashcards del usuario.
func (h *StudyHandler) CreateShareLink(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	link, err := h.svc.CreatePublicShareLink(c.Request.Context(), userID, c.Param("id"))
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusCreated, gin.H{
		"token":      link.Token,
		"url":        link.URL,
		"created_at": link.CreatedAt.UTC().Format(time.RFC3339),
	})
}

// GET /public/flashcards/{token}
// Sirve el snapshot congelado sin autenticación para el visor web estático.
func (h *StudyHandler) GetPublicSnapshot(c *gin.Context) {
	c.Header("Cache-Control", "public, max-age=300")
	snapshot, err := h.svc.GetPublicFlashcardSnapshot(c.Request.Context(), c.Param("token"))
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, snapshot)
}

func (h *StudyHandler) ListQueue(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	limit := 20
	if raw := strings.TrimSpace(c.Query("limit")); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil {
			limit = parsed
		}
	}
	cards, err := h.svc.ListQueue(c.Request.Context(), userID, c.Param("id"), limit)
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"cards": cards})
}

type studyReviewRequest struct {
	Rating string `json:"rating" binding:"required"`
}

func (h *StudyHandler) ReviewCard(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	var req studyReviewRequest
	if !h.bindJSON(c, &req, "Request inválido") {
		return
	}
	card, err := h.svc.ReviewCard(c.Request.Context(), userID, c.Param("id"), req.Rating)
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, card)
}

func (h *StudyHandler) CardImage(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	data, contentType, err := h.svc.GetCardImage(c.Request.Context(), userID, c.Param("id"), c.Param("side"))
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.Header("Cache-Control", "private, max-age=300")
	c.Data(http.StatusOK, contentType, data)
}

// ------------------------------- Sessions -------------------------------

type studySessionRequest struct {
	SubjectID             *string    `json:"subject_id"`
	TimerName             string     `json:"timer_name"`
	FocusMinutes          int        `json:"focus_minutes" binding:"required,min=1,max=720"`
	BreakMinutes          int        `json:"break_minutes" binding:"min=0,max=180"`
	StartedAt             time.Time  `json:"started_at"`
	EndedAt               *time.Time `json:"ended_at"`
	CompletedFocusSeconds int        `json:"completed_focus_seconds"`
	CompletedBreaks       int        `json:"completed_breaks"`
	Status                string     `json:"status"`
}

func (h *StudyHandler) CreateSession(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	var req studySessionRequest
	if !h.bindJSON(c, &req, "Request inválido") {
		return
	}
	session, err := h.svc.CreateSession(c.Request.Context(), userID, model.StudySession{
		SubjectID:             req.SubjectID,
		TimerName:             req.TimerName,
		FocusMinutes:          req.FocusMinutes,
		BreakMinutes:          req.BreakMinutes,
		StartedAt:             req.StartedAt,
		EndedAt:               req.EndedAt,
		CompletedFocusSeconds: req.CompletedFocusSeconds,
		CompletedBreaks:       req.CompletedBreaks,
		Status:                req.Status,
	})
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusCreated, session)
}

func (h *StudyHandler) ListSessions(c *gin.Context) {
	userID, ok := studyUserID(c)
	if !ok {
		return
	}
	days := 7
	if raw := strings.TrimSpace(c.Query("days")); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil {
			days = parsed
		}
	}
	sessions, err := h.svc.ListSessions(c.Request.Context(), userID, days)
	if err != nil {
		handleServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"sessions": sessions})
}
