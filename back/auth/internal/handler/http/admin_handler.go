package http

import (
	"log"
	"net/http"
	"strconv"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/service"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/utils"
)

// AdminHandler expone /admin/* (panel de administración de plataforma).
// Todas las rutas van detrás de RequireAuth + RequirePlatformAdmin.
type AdminHandler struct {
	svc *service.AdminService
}

func NewAdminHandler(svc *service.AdminService) *AdminHandler {
	return &AdminHandler{svc: svc}
}

// RegisterRoutes registra las rutas en un grupo ya protegido.
func (h *AdminHandler) RegisterRoutes(r gin.IRoutes) {
	r.GET("/admin/overview", h.Overview)
	r.GET("/admin/users", h.ListUsers)
	r.PATCH("/admin/users/:id", h.UpdateUser)
	r.GET("/admin/resources/notes", h.ListPublicNotes)
	r.GET("/admin/resources/groups", h.ListGroups)
}

func respondAdminError(c *gin.Context, op string, err error) {
	if se, ok := err.(*service.ServiceError); ok {
		utils.RespondError(c, utils.StatusForCode(se.Code), se.Code, se.Message)
		return
	}
	log.Printf("admin %s fail err=%v", op, err)
	utils.RespondError(c, http.StatusInternalServerError, "internal_error", "Error interno")
}

// Overview maneja GET /admin/overview → métricas de usuarios y plataforma.
func (h *AdminHandler) Overview(c *gin.Context) {
	out, err := h.svc.Overview(c.Request.Context())
	if err != nil {
		respondAdminError(c, "overview", err)
		return
	}
	c.JSON(http.StatusOK, out)
}

// ListUsers maneja GET /admin/users?q=&role=&status=&limit=&offset=.
func (h *AdminHandler) ListUsers(c *gin.Context) {
	limit, _ := strconv.Atoi(c.Query("limit"))
	offset, _ := strconv.Atoi(c.Query("offset"))
	page, err := h.svc.ListUsers(c.Request.Context(), repository.AdminUserFilter{
		Query:  c.Query("q"),
		Role:   c.Query("role"),
		Status: c.Query("status"),
		Limit:  limit,
		Offset: offset,
	})
	if err != nil {
		respondAdminError(c, "list_users", err)
		return
	}
	c.JSON(http.StatusOK, page)
}

type adminUpdateRequest struct {
	PlatformRole *string `json:"platform_role"`
	Status       *string `json:"status"`
}

// UpdateUser maneja PATCH /admin/users/:id {platform_role?, status?}.
func (h *AdminHandler) UpdateUser(c *gin.Context) {
	targetID := c.Param("id")
	if !utils.ValidateUUID(targetID) {
		utils.RespondError(c, http.StatusNotFound, utils.ErrUserNotFound, utils.MessageForCode(utils.ErrUserNotFound))
		return
	}
	var req adminUpdateRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		utils.RespondError(c, http.StatusBadRequest, "bad_request", "Request inválido")
		return
	}
	actorID, _ := middleware.GetUserID(c)
	out, err := h.svc.UpdateUser(c.Request.Context(), actorID, targetID, req.PlatformRole, req.Status)
	if err != nil {
		respondAdminError(c, "update_user", err)
		return
	}
	log.Printf("admin update_user actor=%s target=%s role=%v status=%v", actorID, targetID, deref(req.PlatformRole), deref(req.Status))
	c.JSON(http.StatusOK, out)
}

// ListPublicNotes maneja GET /admin/resources/notes?q= (solo lectura).
func (h *AdminHandler) ListPublicNotes(c *gin.Context) {
	items, err := h.svc.ListPublicNotes(c.Request.Context(), c.Query("q"))
	if err != nil {
		respondAdminError(c, "list_notes", err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": items})
}

// ListGroups maneja GET /admin/resources/groups?q= (solo lectura).
func (h *AdminHandler) ListGroups(c *gin.Context) {
	items, err := h.svc.ListGroups(c.Request.Context(), c.Query("q"))
	if err != nil {
		respondAdminError(c, "list_groups", err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": items})
}

func deref(v *string) string {
	if v == nil {
		return "-"
	}
	return *v
}
