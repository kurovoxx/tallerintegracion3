package http

import (
	"net/http"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/service"
)

// PrerequisitesHandler maneja prerrequisitos entre ramos de una malla propia.
type PrerequisitesHandler struct {
	svc *service.PrerequisiteService
}

func NewPrerequisitesHandler(svc *service.PrerequisiteService) *PrerequisitesHandler {
	return &PrerequisitesHandler{svc: svc}
}

type prerequisiteRequest struct {
	RequiredSubjectID string `json:"required_subject_id"`
}

// Create maneja POST /subjects/:id/prerequisites → 201 {id}.
func (h *PrerequisitesHandler) Create(c *gin.Context) {
	started := time.Now()
	userID, ok := requireUserID(c, "CreatePrerequisite", started)
	if !ok {
		return
	}
	var req prerequisiteRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		badBody(c, "CreatePrerequisite", userID, started)
		return
	}
	out, err := h.svc.Create(c.Request.Context(), userID, c.Param("id"), req.RequiredSubjectID)
	if err != nil {
		respondServiceError(c, "CreatePrerequisite", userID, started, err)
		return
	}
	logAcademicOp(c, "CreatePrerequisite", http.StatusCreated, userID, started, "")
	c.JSON(http.StatusCreated, gin.H{"id": out.ID})
}

// ListBySubject maneja GET /subjects/:id/prerequisites → 200 {items}.
func (h *PrerequisitesHandler) ListBySubject(c *gin.Context) {
	started := time.Now()
	userID, ok := requireUserID(c, "ListPrerequisites", started)
	if !ok {
		return
	}
	out, err := h.svc.ListBySubject(c.Request.Context(), userID, c.Param("id"))
	if err != nil {
		respondServiceError(c, "ListPrerequisites", userID, started, err)
		return
	}
	logAcademicOp(c, "ListPrerequisites", http.StatusOK, userID, started, "")
	c.JSON(http.StatusOK, gin.H{"items": out})
}

// ListByCurriculum maneja GET /curricula/:id/prerequisites → 200 {items}.
func (h *PrerequisitesHandler) ListByCurriculum(c *gin.Context) {
	started := time.Now()
	userID, ok := requireUserID(c, "ListCurriculumPrerequisites", started)
	if !ok {
		return
	}
	out, err := h.svc.ListByCurriculum(c.Request.Context(), userID, c.Param("id"))
	if err != nil {
		respondServiceError(c, "ListCurriculumPrerequisites", userID, started, err)
		return
	}
	logAcademicOp(c, "ListCurriculumPrerequisites", http.StatusOK, userID, started, "")
	c.JSON(http.StatusOK, gin.H{"items": out})
}

// Delete maneja DELETE /prerequisites/:id → 204.
func (h *PrerequisitesHandler) Delete(c *gin.Context) {
	started := time.Now()
	userID, ok := requireUserID(c, "DeletePrerequisite", started)
	if !ok {
		return
	}
	if err := h.svc.Delete(c.Request.Context(), userID, c.Param("id")); err != nil {
		respondServiceError(c, "DeletePrerequisite", userID, started, err)
		return
	}
	logAcademicOp(c, "DeletePrerequisite", http.StatusNoContent, userID, started, "")
	c.AbortWithStatus(http.StatusNoContent)
}
