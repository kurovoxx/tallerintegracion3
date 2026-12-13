package http

import (
	"errors"
	"html"
	"io"
	"log"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/githubapp"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/service"
)

// maxWebhookBody acota lo que se lee de una entrega (GitHub corta en 25 MB;
// un push enorme no aporta nada más al feed que su encabezado).
const maxWebhookBody = 5 << 20

// GitHubHandler expone la integración GitHub App + webhooks.
type GitHubHandler struct {
	svc *service.GitHubService
	// returnURL: adónde volver tras el callback de instalación (front). Vacío
	// = página HTML mínima que pide volver a la app.
	returnURL string
}

func NewGitHubHandler(svc *service.GitHubService, returnURL string) *GitHubHandler {
	return &GitHubHandler{svc: svc, returnURL: strings.TrimSpace(returnURL)}
}

// RegisterRoutes registra las rutas de grupo (requieren JWT).
func (h *GitHubHandler) RegisterRoutes(r gin.IRoutes) {
	r.GET("/groups/:id/github", h.Status)
	r.DELETE("/groups/:id/github", h.Disconnect)
	r.POST("/groups/:id/github/install", h.StartInstall)
	r.GET("/groups/:id/github/repositories", h.Repositories)
	r.PUT("/groups/:id/github/repository", h.SelectRepository)
	r.GET("/groups/:id/github/commits", h.Commits)
	r.GET("/groups/:id/github/issues", h.Issues)
	r.POST("/groups/:id/github/issues", h.CreateIssue)
	r.GET("/groups/:id/github/pulls", h.PullRequests)
	r.GET("/groups/:id/github/events", h.Events)
}

// RegisterPublicRoutes registra callback y webhook: los llama GitHub (o el
// navegador redirigido por GitHub), así que no llevan JWT. El callback se
// protege con el state de un solo uso + OAuth; el webhook, con la firma.
func (h *GitHubHandler) RegisterPublicRoutes(r gin.IRoutes) {
	r.GET("/github/callback", h.Callback)
	r.POST("/github/webhook", h.Webhook)
}

// githubFail traduce errores de dominio a HTTP.
func githubFail(c *gin.Context, op string, err error) {
	switch {
	case errors.Is(err, service.ErrInvalidGroupID):
		fail(c, op, http.StatusBadRequest, "invalid_group_id", err.Error())
	case errors.Is(err, service.ErrInvalidUserID):
		fail(c, op, http.StatusBadRequest, "invalid_user_id", err.Error())
	case errors.Is(err, service.ErrGroupNotFound):
		fail(c, op, http.StatusNotFound, "group_not_found", "group not found")
	case errors.Is(err, service.ErrForbidden):
		fail(c, op, http.StatusForbidden, "forbidden", "not allowed for your role in this group")
	case errors.Is(err, service.ErrGitHubNotConfigured):
		fail(c, op, http.StatusServiceUnavailable, "github_not_configured", err.Error())
	case errors.Is(err, service.ErrGitHubNotConnected):
		fail(c, op, http.StatusNotFound, "github_not_connected", err.Error())
	case errors.Is(err, service.ErrGitHubRepoNotSelected):
		fail(c, op, http.StatusConflict, "github_repo_not_selected", err.Error())
	case errors.Is(err, service.ErrGitHubRepoNotAllowed):
		fail(c, op, http.StatusUnprocessableEntity, "github_repo_not_allowed", err.Error())
	case errors.Is(err, service.ErrGitHubInvalidIssue):
		fail(c, op, http.StatusBadRequest, "invalid_issue", err.Error())
	case errors.Is(err, service.ErrGitHubUpstream):
		log.Printf("github upstream (%s): %v", op, err)
		fail(c, op, http.StatusBadGateway, "github_upstream", "GitHub rejected or failed the request")
	default:
		log.Printf("github %s internal error: %v", op, err)
		fail(c, op, http.StatusInternalServerError, "internal", "github integration error")
	}
}

func (h *GitHubHandler) user(c *gin.Context, op string) (string, bool) {
	userID, ok := middleware.GetUserID(c)
	if !ok {
		fail(c, op, http.StatusUnauthorized, "unauthorized", "unauthorized")
	}
	return userID, ok
}

func queryLimit(c *gin.Context) int {
	n, _ := strconv.Atoi(c.Query("limit"))
	return n
}

func (h *GitHubHandler) Status(c *gin.Context) {
	uid, ok := h.user(c, "GitHubStatus")
	if !ok {
		return
	}
	st, err := h.svc.Status(c.Request.Context(), c.Param("id"), uid)
	if err != nil {
		githubFail(c, "GitHubStatus", err)
		return
	}
	c.JSON(http.StatusOK, st)
}

func (h *GitHubHandler) StartInstall(c *gin.Context) {
	uid, ok := h.user(c, "GitHubStartInstall")
	if !ok {
		return
	}
	installURL, err := h.svc.StartInstall(c.Request.Context(), c.Param("id"), uid)
	if err != nil {
		githubFail(c, "GitHubStartInstall", err)
		return
	}
	logOp(c, "GitHubStartInstall", http.StatusOK, "group_id="+c.Param("id"))
	c.JSON(http.StatusOK, gin.H{"install_url": installURL})
}

func (h *GitHubHandler) Repositories(c *gin.Context) {
	uid, ok := h.user(c, "GitHubRepositories")
	if !ok {
		return
	}
	repos, err := h.svc.Repositories(c.Request.Context(), c.Param("id"), uid)
	if err != nil {
		githubFail(c, "GitHubRepositories", err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"repositories": repos})
}

type selectRepoRequest struct {
	FullName string `json:"full_name" binding:"required,max=200"`
}

func (h *GitHubHandler) SelectRepository(c *gin.Context) {
	uid, ok := h.user(c, "GitHubSelectRepository")
	if !ok {
		return
	}
	var req selectRepoRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		fail(c, "GitHubSelectRepository", http.StatusBadRequest, "invalid_body", err.Error())
		return
	}
	repo, err := h.svc.SelectRepository(c.Request.Context(), c.Param("id"), uid, req.FullName)
	if err != nil {
		githubFail(c, "GitHubSelectRepository", err)
		return
	}
	logOp(c, "GitHubSelectRepository", http.StatusOK, "group_id="+c.Param("id")+" repo="+repo.FullName)
	c.JSON(http.StatusOK, gin.H{"repository": repo})
}

func (h *GitHubHandler) Disconnect(c *gin.Context) {
	uid, ok := h.user(c, "GitHubDisconnect")
	if !ok {
		return
	}
	if err := h.svc.Disconnect(c.Request.Context(), c.Param("id"), uid); err != nil {
		githubFail(c, "GitHubDisconnect", err)
		return
	}
	logOp(c, "GitHubDisconnect", http.StatusNoContent, "group_id="+c.Param("id"))
	c.Status(http.StatusNoContent)
}

func (h *GitHubHandler) Commits(c *gin.Context) {
	uid, ok := h.user(c, "GitHubCommits")
	if !ok {
		return
	}
	out, err := h.svc.Commits(c.Request.Context(), c.Param("id"), uid, queryLimit(c))
	if err != nil {
		githubFail(c, "GitHubCommits", err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"commits": out})
}

func (h *GitHubHandler) Issues(c *gin.Context) {
	uid, ok := h.user(c, "GitHubIssues")
	if !ok {
		return
	}
	out, err := h.svc.Issues(c.Request.Context(), c.Param("id"), uid, c.Query("state"), queryLimit(c))
	if err != nil {
		githubFail(c, "GitHubIssues", err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"issues": out})
}

type createIssueRequest struct {
	Title string `json:"title"`
	Body  string `json:"body"`
}

func (h *GitHubHandler) CreateIssue(c *gin.Context) {
	uid, ok := h.user(c, "GitHubCreateIssue")
	if !ok {
		return
	}
	var req createIssueRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		fail(c, "GitHubCreateIssue", http.StatusBadRequest, "invalid_body", err.Error())
		return
	}
	issue, err := h.svc.CreateIssue(c.Request.Context(), c.Param("id"), uid, req.Title, req.Body)
	if err != nil {
		githubFail(c, "GitHubCreateIssue", err)
		return
	}
	logOp(c, "GitHubCreateIssue", http.StatusCreated, "group_id="+c.Param("id")+" number="+strconv.Itoa(issue.Number))
	c.JSON(http.StatusCreated, gin.H{"issue": issue})
}

func (h *GitHubHandler) PullRequests(c *gin.Context) {
	uid, ok := h.user(c, "GitHubPulls")
	if !ok {
		return
	}
	out, err := h.svc.PullRequests(c.Request.Context(), c.Param("id"), uid, c.Query("state"), queryLimit(c))
	if err != nil {
		githubFail(c, "GitHubPulls", err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"pull_requests": out})
}

func (h *GitHubHandler) Events(c *gin.Context) {
	uid, ok := h.user(c, "GitHubEvents")
	if !ok {
		return
	}
	out, err := h.svc.Events(c.Request.Context(), c.Param("id"), uid)
	if err != nil {
		githubFail(c, "GitHubEvents", err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"events": out})
}

// Callback recibe el redirect de GitHub tras instalar la App
// (?installation_id&setup_action&state&code) y vuelve al front.
func (h *GitHubHandler) Callback(c *gin.Context) {
	installationID, _ := strconv.ParseInt(c.Query("installation_id"), 10, 64)
	groupID, err := h.svc.CompleteInstall(c.Request.Context(), c.Query("state"),
		installationID, c.Query("code"), c.Query("setup_action"))
	result, reason := "connected", ""
	switch {
	case err == nil:
	case errors.Is(err, service.ErrGitHubInstallPending):
		result = "pending"
	default:
		result = "error"
		reason = callbackReason(err)
		log.Printf("github callback: %v", err)
	}
	logOp(c, "GitHubCallback", http.StatusFound, "result="+result+" group_id="+groupID)
	h.finishCallback(c, result, reason, groupID)
}

func callbackReason(err error) string {
	switch {
	case errors.Is(err, service.ErrGitHubInvalidState):
		return "invalid_state"
	case errors.Is(err, service.ErrGitHubInstallNotVerified):
		return "not_verified"
	case errors.Is(err, service.ErrForbidden):
		return "forbidden"
	case errors.Is(err, service.ErrGitHubNotConfigured):
		return "not_configured"
	case errors.Is(err, service.ErrGitHubUpstream):
		return "github_upstream"
	default:
		return "internal"
	}
}

func (h *GitHubHandler) finishCallback(c *gin.Context, result, reason, groupID string) {
	if h.returnURL != "" {
		if u, err := url.Parse(h.returnURL); err == nil {
			q := u.Query()
			q.Set("github", result)
			if groupID != "" {
				q.Set("group_id", groupID)
			}
			if reason != "" {
				q.Set("reason", reason)
			}
			u.RawQuery = q.Encode()
			c.Redirect(http.StatusFound, u.String())
			return
		}
	}
	messages := map[string]string{
		"connected": "Repositorio de GitHub conectado. Ya puedes volver a la app.",
		"pending":   "La instalación quedó pendiente de aprobación del dueño de la organización.",
		"error":     "No se pudo conectar GitHub (" + reason + "). Vuelve a la app e inténtalo de nuevo.",
	}
	status := http.StatusOK
	if result == "error" {
		status = http.StatusBadRequest
	}
	c.Header("Content-Type", "text/html; charset=utf-8")
	c.String(status, "<!doctype html><meta charset=\"utf-8\"><title>GitHub</title><p>%s</p>",
		html.EscapeString(messages[result]))
}

// Webhook recibe entregas de GitHub. Responde 401 si la firma no valida,
// 503 si el servidor no tiene secreto configurado (fail-closed).
func (h *GitHubHandler) Webhook(c *gin.Context) {
	body, err := io.ReadAll(http.MaxBytesReader(c.Writer, c.Request.Body, maxWebhookBody))
	if err != nil {
		fail(c, "GitHubWebhook", http.StatusRequestEntityTooLarge, "payload_too_large", "webhook payload too large")
		return
	}
	res, err := h.svc.HandleWebhook(c.Request.Context(),
		c.GetHeader(githubapp.SignatureHeader),
		c.GetHeader("X-GitHub-Event"),
		c.GetHeader("X-GitHub-Delivery"),
		body)
	switch {
	case err == nil:
	case errors.Is(err, service.ErrGitHubBadSignature):
		fail(c, "GitHubWebhook", http.StatusUnauthorized, "invalid_signature", err.Error())
		return
	case errors.Is(err, service.ErrGitHubNotConfigured):
		fail(c, "GitHubWebhook", http.StatusServiceUnavailable, "github_not_configured", err.Error())
		return
	case errors.Is(err, service.ErrGitHubBadPayload):
		fail(c, "GitHubWebhook", http.StatusBadRequest, "invalid_payload", err.Error())
		return
	default:
		log.Printf("github webhook internal error: %v", err)
		fail(c, "GitHubWebhook", http.StatusInternalServerError, "internal", "could not process webhook")
		return
	}
	status := http.StatusOK
	if !res.Handled {
		status = http.StatusAccepted
	}
	logOp(c, "GitHubWebhook", status, "event="+res.Event+" recorded="+strconv.Itoa(res.Recorded))
	c.JSON(status, res)
}
