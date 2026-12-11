package service

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/githubapp"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/model"
)

var (
	ErrGitHubNotConfigured      = errors.New("github integration is not configured on the server")
	ErrGitHubNotConnected       = errors.New("github is not connected for this group")
	ErrGitHubRepoNotSelected    = errors.New("no github repository selected for this group")
	ErrGitHubInvalidState       = errors.New("invalid or expired github install state")
	ErrGitHubInstallPending     = errors.New("github installation is pending approval by the organization owner")
	ErrGitHubInstallNotVerified = errors.New("could not verify that you can access this github installation")
	ErrGitHubRepoNotAllowed     = errors.New("repository is not accessible by this installation")
	ErrGitHubInvalidIssue       = errors.New("issue title is required (max 256 chars) and body max 65536 chars")
	ErrGitHubBadSignature       = errors.New("invalid webhook signature")
	ErrGitHubBadPayload         = errors.New("invalid webhook payload")
	ErrGitHubUpstream           = errors.New("github api error")
)

const (
	githubStateTTL    = 15 * time.Minute
	githubEventsLimit = 30
)

// GitHubStore es la persistencia de la integración. *repository.GitHubRepository
// la implementa contra Postgres y MemoryGitHubStore en tests.
type GitHubStore interface {
	// GroupRole: exists=false si el grupo no existe; role "" si no es miembro.
	GroupRole(ctx context.Context, groupID, userID string) (exists bool, role string, err error)
	SaveInstallState(ctx context.Context, st model.GitHubInstallState) error
	// ConsumeInstallState borra el state y lo devuelve si no había expirado.
	ConsumeInstallState(ctx context.Context, state string, now time.Time) (model.GitHubInstallState, bool, error)
	GetGitHubLink(ctx context.Context, groupID string) (model.GitHubLink, bool, error)
	UpsertGitHubLink(ctx context.Context, link model.GitHubLink) error
	DeleteGitHubLink(ctx context.Context, groupID string) error
	DeleteLinksByInstallation(ctx context.Context, installationID int64) (int64, error)
	ClearRepoForInstallation(ctx context.Context, installationID int64, repoIDs []int64) error
	GroupsForRepo(ctx context.Context, repoID int64) ([]string, error)
	// InsertGitHubEvent devuelve false si (group, delivery) ya existía.
	InsertGitHubEvent(ctx context.Context, ev model.GitHubEvent) (bool, error)
	ListGitHubEvents(ctx context.Context, groupID string, limit int) ([]model.GitHubEvent, error)
}

// GitHubAPI es lo que el servicio necesita de GitHub (*githubapp.Client).
type GitHubAPI interface {
	Config() githubapp.Config
	InstallationRepos(ctx context.Context, installationID int64) ([]githubapp.Repo, error)
	Commits(ctx context.Context, installationID int64, fullName string, limit int) ([]githubapp.Commit, error)
	Issues(ctx context.Context, installationID int64, fullName, state string, limit int) ([]githubapp.Issue, error)
	PullRequests(ctx context.Context, installationID int64, fullName, state string, limit int) ([]githubapp.PullRequest, error)
	CreateIssue(ctx context.Context, installationID int64, fullName, title, body string) (githubapp.Issue, error)
	UserCanAccessInstallation(ctx context.Context, code string, installationID int64) (bool, error)
	ForgetInstallation(installationID int64)
}

// GitHubService conecta grupos con repositorios vía GitHub App.
//
// Permisos: cualquier miembro ve el estado, los datos del repo y el feed de
// eventos, y puede crear issues; solo un admin conecta, elige o desconecta
// el repositorio.
type GitHubService struct {
	store GitHubStore
	api   GitHubAPI // nil = integración sin configurar
	now   func() time.Time
}

func NewGitHubService(store GitHubStore, api GitHubAPI) *GitHubService {
	return &GitHubService{store: store, api: api, now: time.Now}
}

// Configured indica si el servidor tiene la GitHub App configurada.
func (s *GitHubService) Configured() bool {
	return s.api != nil && s.api.Config().Ready()
}

// GitHubStatus es la respuesta de GET /groups/:id/github.
type GitHubStatus struct {
	Configured     bool               `json:"configured"`
	Connected      bool               `json:"connected"`
	IsAdmin        bool               `json:"is_admin"`
	InstallationID int64              `json:"installation_id,omitempty"`
	Repository     *GitHubRepoSummary `json:"repository"`
}

// GitHubRepoSummary es el repositorio elegido para el grupo.
type GitHubRepoSummary struct {
	ID            int64  `json:"id"`
	FullName      string `json:"full_name"`
	HTMLURL       string `json:"html_url"`
	DefaultBranch string `json:"default_branch,omitempty"`
}

func validIDs(groupID, userID string) error {
	if _, err := uuid.Parse(strings.TrimSpace(groupID)); err != nil {
		return ErrInvalidGroupID
	}
	if _, err := uuid.Parse(strings.TrimSpace(userID)); err != nil {
		return ErrInvalidUserID
	}
	return nil
}

// requireMember devuelve si el usuario es admin; error si no es miembro.
func (s *GitHubService) requireMember(ctx context.Context, groupID, userID string) (bool, error) {
	if err := validIDs(groupID, userID); err != nil {
		return false, err
	}
	exists, role, err := s.store.GroupRole(ctx, groupID, userID)
	if err != nil {
		return false, err
	}
	if !exists {
		return false, ErrGroupNotFound
	}
	if role == "" {
		return false, ErrForbidden
	}
	return role == "admin", nil
}

func (s *GitHubService) requireAdmin(ctx context.Context, groupID, userID string) error {
	isAdmin, err := s.requireMember(ctx, groupID, userID)
	if err != nil {
		return err
	}
	if !isAdmin {
		return ErrForbidden
	}
	return nil
}

func (s *GitHubService) requireConfigured() error {
	if !s.Configured() {
		return ErrGitHubNotConfigured
	}
	return nil
}

// upstream traduce errores de la API de GitHub a un error de dominio.
func upstream(err error) error {
	if err == nil {
		return nil
	}
	var apiErr *githubapp.APIError
	if errors.As(err, &apiErr) {
		return fmt.Errorf("%w: %d %s", ErrGitHubUpstream, apiErr.Status, apiErr.Message)
	}
	return fmt.Errorf("%w: %v", ErrGitHubUpstream, err)
}

// Status devuelve el estado de la integración del grupo (cualquier miembro).
func (s *GitHubService) Status(ctx context.Context, groupID, userID string) (GitHubStatus, error) {
	isAdmin, err := s.requireMember(ctx, groupID, userID)
	if err != nil {
		return GitHubStatus{}, err
	}
	st := GitHubStatus{Configured: s.Configured(), IsAdmin: isAdmin}
	link, ok, err := s.store.GetGitHubLink(ctx, groupID)
	if err != nil {
		return GitHubStatus{}, err
	}
	if ok {
		st.Connected = true
		st.InstallationID = link.InstallationID
		if link.RepoID != 0 {
			st.Repository = &GitHubRepoSummary{
				ID: link.RepoID, FullName: link.RepoFullName,
				HTMLURL: link.RepoHTMLURL, DefaultBranch: link.DefaultBranch,
			}
		}
	}
	return st, nil
}

// StartInstall crea un state de un solo uso y devuelve la URL para instalar
// la App. Solo admin.
func (s *GitHubService) StartInstall(ctx context.Context, groupID, userID string) (string, error) {
	if err := s.requireConfigured(); err != nil {
		return "", err
	}
	if err := s.requireAdmin(ctx, groupID, userID); err != nil {
		return "", err
	}
	buf := make([]byte, 32)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	state := hex.EncodeToString(buf)
	if err := s.store.SaveInstallState(ctx, model.GitHubInstallState{
		State: state, GroupID: groupID, UserID: userID,
		ExpiresAt: s.now().Add(githubStateTTL),
	}); err != nil {
		return "", err
	}
	return s.api.Config().InstallURL(state), nil
}

// CompleteInstall procesa el callback de GitHub tras instalar la App:
// valida el state, verifica con OAuth que quien instaló tiene acceso a la
// instalación y la liga al grupo. Si la instalación da acceso a un único
// repositorio, queda elegido automáticamente. Devuelve el group_id.
func (s *GitHubService) CompleteInstall(ctx context.Context, state string, installationID int64, code, setupAction string) (string, error) {
	if err := s.requireConfigured(); err != nil {
		return "", err
	}
	state = strings.TrimSpace(state)
	if state == "" || len(state) > 64 {
		return "", ErrGitHubInvalidState
	}
	st, ok, err := s.store.ConsumeInstallState(ctx, state, s.now())
	if err != nil {
		return "", err
	}
	if !ok {
		return "", ErrGitHubInvalidState
	}
	if setupAction == "request" || installationID <= 0 {
		return st.GroupID, ErrGitHubInstallPending
	}
	// El state se emitió para un admin; se revalida por si dejó de serlo.
	if err := s.requireAdmin(ctx, st.GroupID, st.UserID); err != nil {
		return st.GroupID, err
	}
	allowed, err := s.api.UserCanAccessInstallation(ctx, code, installationID)
	if err != nil {
		return st.GroupID, upstream(err)
	}
	if !allowed {
		return st.GroupID, ErrGitHubInstallNotVerified
	}
	repos, err := s.api.InstallationRepos(ctx, installationID)
	if err != nil {
		return st.GroupID, upstream(err)
	}
	link := model.GitHubLink{GroupID: st.GroupID, InstallationID: installationID, ConnectedBy: st.UserID}
	if len(repos) == 1 {
		setRepo(&link, repos[0])
	}
	if err := s.store.UpsertGitHubLink(ctx, link); err != nil {
		return st.GroupID, err
	}
	return st.GroupID, nil
}

func setRepo(link *model.GitHubLink, r githubapp.Repo) {
	link.RepoID = r.ID
	link.RepoFullName = r.FullName
	link.RepoHTMLURL = r.HTMLURL
	link.DefaultBranch = r.DefaultBranch
}

func (s *GitHubService) linkFor(ctx context.Context, groupID string) (model.GitHubLink, error) {
	link, ok, err := s.store.GetGitHubLink(ctx, groupID)
	if err != nil {
		return model.GitHubLink{}, err
	}
	if !ok {
		return model.GitHubLink{}, ErrGitHubNotConnected
	}
	return link, nil
}

// Repositories lista los repos accesibles por la instalación del grupo.
func (s *GitHubService) Repositories(ctx context.Context, groupID, userID string) ([]githubapp.Repo, error) {
	if err := s.requireConfigured(); err != nil {
		return nil, err
	}
	if _, err := s.requireMember(ctx, groupID, userID); err != nil {
		return nil, err
	}
	link, err := s.linkFor(ctx, groupID)
	if err != nil {
		return nil, err
	}
	repos, err := s.api.InstallationRepos(ctx, link.InstallationID)
	return repos, upstream(err)
}

// SelectRepository elige el repositorio del grupo entre los que permite la
// instalación. Solo admin.
func (s *GitHubService) SelectRepository(ctx context.Context, groupID, userID, fullName string) (GitHubRepoSummary, error) {
	if err := s.requireConfigured(); err != nil {
		return GitHubRepoSummary{}, err
	}
	if err := s.requireAdmin(ctx, groupID, userID); err != nil {
		return GitHubRepoSummary{}, err
	}
	link, err := s.linkFor(ctx, groupID)
	if err != nil {
		return GitHubRepoSummary{}, err
	}
	repos, err := s.api.InstallationRepos(ctx, link.InstallationID)
	if err != nil {
		return GitHubRepoSummary{}, upstream(err)
	}
	fullName = strings.TrimSpace(fullName)
	for _, r := range repos {
		if strings.EqualFold(r.FullName, fullName) {
			setRepo(&link, r)
			if err := s.store.UpsertGitHubLink(ctx, link); err != nil {
				return GitHubRepoSummary{}, err
			}
			return GitHubRepoSummary{ID: r.ID, FullName: r.FullName, HTMLURL: r.HTMLURL, DefaultBranch: r.DefaultBranch}, nil
		}
	}
	return GitHubRepoSummary{}, ErrGitHubRepoNotAllowed
}

// Disconnect quita la conexión del grupo (no desinstala la App en GitHub,
// que puede estar en uso por otros grupos). Solo admin.
func (s *GitHubService) Disconnect(ctx context.Context, groupID, userID string) error {
	if err := s.requireAdmin(ctx, groupID, userID); err != nil {
		return err
	}
	return s.store.DeleteGitHubLink(ctx, groupID)
}

// repoFor exige miembro + integración configurada + repo elegido.
func (s *GitHubService) repoFor(ctx context.Context, groupID, userID string) (model.GitHubLink, error) {
	if err := s.requireConfigured(); err != nil {
		return model.GitHubLink{}, err
	}
	if _, err := s.requireMember(ctx, groupID, userID); err != nil {
		return model.GitHubLink{}, err
	}
	link, err := s.linkFor(ctx, groupID)
	if err != nil {
		return model.GitHubLink{}, err
	}
	if link.RepoID == 0 || link.RepoFullName == "" {
		return model.GitHubLink{}, ErrGitHubRepoNotSelected
	}
	return link, nil
}

func (s *GitHubService) Commits(ctx context.Context, groupID, userID string, limit int) ([]githubapp.Commit, error) {
	link, err := s.repoFor(ctx, groupID, userID)
	if err != nil {
		return nil, err
	}
	out, err := s.api.Commits(ctx, link.InstallationID, link.RepoFullName, limit)
	return out, upstream(err)
}

func (s *GitHubService) Issues(ctx context.Context, groupID, userID, state string, limit int) ([]githubapp.Issue, error) {
	link, err := s.repoFor(ctx, groupID, userID)
	if err != nil {
		return nil, err
	}
	out, err := s.api.Issues(ctx, link.InstallationID, link.RepoFullName, state, limit)
	return out, upstream(err)
}

func (s *GitHubService) PullRequests(ctx context.Context, groupID, userID, state string, limit int) ([]githubapp.PullRequest, error) {
	link, err := s.repoFor(ctx, groupID, userID)
	if err != nil {
		return nil, err
	}
	out, err := s.api.PullRequests(ctx, link.InstallationID, link.RepoFullName, state, limit)
	return out, upstream(err)
}

// CreateIssue crea un issue en el repo del grupo (cualquier miembro).
func (s *GitHubService) CreateIssue(ctx context.Context, groupID, userID, title, body string) (githubapp.Issue, error) {
	title = strings.TrimSpace(title)
	body = strings.TrimSpace(body)
	if title == "" || utf8.RuneCountInString(title) > 256 || utf8.RuneCountInString(body) > 65536 {
		return githubapp.Issue{}, ErrGitHubInvalidIssue
	}
	link, err := s.repoFor(ctx, groupID, userID)
	if err != nil {
		return githubapp.Issue{}, err
	}
	issue, err := s.api.CreateIssue(ctx, link.InstallationID, link.RepoFullName, title, body)
	return issue, upstream(err)
}

// Events devuelve los últimos eventos de webhook del grupo (cualquier miembro).
func (s *GitHubService) Events(ctx context.Context, groupID, userID string) ([]model.GitHubEvent, error) {
	if _, err := s.requireMember(ctx, groupID, userID); err != nil {
		return nil, err
	}
	return s.store.ListGitHubEvents(ctx, groupID, githubEventsLimit)
}

// ---------------------------------------------------------------------------
// Webhooks
// ---------------------------------------------------------------------------

// webhookPayload cubre los campos que se usan de push, issues,
// pull_request, installation e installation_repositories.
type webhookPayload struct {
	Action       string `json:"action"`
	Installation *struct {
		ID int64 `json:"id"`
	} `json:"installation"`
	Repository *struct {
		ID       int64  `json:"id"`
		FullName string `json:"full_name"`
	} `json:"repository"`
	Sender *struct {
		Login string `json:"login"`
	} `json:"sender"`
	// push
	Ref     string `json:"ref"`
	Compare string `json:"compare"`
	Deleted bool   `json:"deleted"`
	Commits []struct {
		ID string `json:"id"`
	} `json:"commits"`
	HeadCommit *struct {
		Message string `json:"message"`
	} `json:"head_commit"`
	Pusher *struct {
		Name string `json:"name"`
	} `json:"pusher"`
	// issues
	Issue *struct {
		Number  int    `json:"number"`
		Title   string `json:"title"`
		HTMLURL string `json:"html_url"`
	} `json:"issue"`
	// pull_request
	PullRequest *struct {
		Number  int    `json:"number"`
		Title   string `json:"title"`
		HTMLURL string `json:"html_url"`
		Merged  bool   `json:"merged"`
	} `json:"pull_request"`
	// installation_repositories
	RepositoriesRemoved []struct {
		ID int64 `json:"id"`
	} `json:"repositories_removed"`
}

// WebhookResult resume qué se hizo con una entrega.
type WebhookResult struct {
	Event    string `json:"event"`
	Handled  bool   `json:"handled"`
	Recorded int    `json:"recorded"`
}

// HandleWebhook valida la firma X-Hub-Signature-256 y procesa la entrega.
// Eventos no relevantes se aceptan sin efecto (Handled=false).
func (s *GitHubService) HandleWebhook(ctx context.Context, signature, event, deliveryID string, body []byte) (WebhookResult, error) {
	res := WebhookResult{Event: event}
	if s.api == nil || s.api.Config().WebhookSecret == "" {
		return res, ErrGitHubNotConfigured
	}
	if !githubapp.VerifySignature([]byte(s.api.Config().WebhookSecret), body, signature) {
		return res, ErrGitHubBadSignature
	}
	if event == "ping" {
		res.Handled = true
		return res, nil
	}
	var p webhookPayload
	if err := json.Unmarshal(body, &p); err != nil {
		return res, ErrGitHubBadPayload
	}
	deliveryID = strings.TrimSpace(deliveryID)
	if deliveryID == "" || len(deliveryID) > 100 {
		return res, ErrGitHubBadPayload
	}

	switch event {
	case "installation":
		if p.Installation == nil {
			return res, ErrGitHubBadPayload
		}
		if p.Action == "deleted" || p.Action == "suspend" {
			if _, err := s.store.DeleteLinksByInstallation(ctx, p.Installation.ID); err != nil {
				return res, err
			}
			s.api.ForgetInstallation(p.Installation.ID)
			res.Handled = true
		}
		return res, nil
	case "installation_repositories":
		if p.Installation == nil {
			return res, ErrGitHubBadPayload
		}
		if p.Action == "removed" && len(p.RepositoriesRemoved) > 0 {
			ids := make([]int64, 0, len(p.RepositoriesRemoved))
			for _, r := range p.RepositoriesRemoved {
				ids = append(ids, r.ID)
			}
			if err := s.store.ClearRepoForInstallation(ctx, p.Installation.ID, ids); err != nil {
				return res, err
			}
			res.Handled = true
		}
		return res, nil
	}

	ev, ok := summarizeEvent(event, p)
	if !ok || p.Repository == nil {
		return res, nil
	}
	groups, err := s.store.GroupsForRepo(ctx, p.Repository.ID)
	if err != nil {
		return res, err
	}
	res.Handled = true
	for _, gid := range groups {
		ev.GroupID = gid
		ev.DeliveryID = deliveryID
		inserted, err := s.store.InsertGitHubEvent(ctx, ev)
		if err != nil {
			return res, err
		}
		if inserted {
			res.Recorded++
		}
	}
	return res, nil
}

func firstLine(s string) string {
	s = strings.TrimSpace(s)
	if i := strings.IndexByte(s, '\n'); i >= 0 {
		s = s[:i]
	}
	if utf8.RuneCountInString(s) > 140 {
		s = string([]rune(s)[:140]) + "…"
	}
	return s
}

var issueActions = map[string]string{
	"opened": "abierto", "closed": "cerrado", "reopened": "reabierto",
}

var prActions = map[string]string{
	"opened": "abierto", "closed": "cerrado", "reopened": "reabierto",
	"ready_for_review": "listo para revisión",
}

// summarizeEvent convierte una entrega en una línea legible para el feed.
func summarizeEvent(event string, p webhookPayload) (model.GitHubEvent, bool) {
	actor := ""
	if p.Sender != nil {
		actor = p.Sender.Login
	}
	switch event {
	case "push":
		branch := strings.TrimPrefix(p.Ref, "refs/heads/")
		if p.Deleted {
			return model.GitHubEvent{EventType: event, Title: "Rama " + branch + " eliminada", Actor: actor}, true
		}
		n := len(p.Commits)
		if n == 0 {
			return model.GitHubEvent{}, false
		}
		noun := "commits"
		if n == 1 {
			noun = "commit"
		}
		title := fmt.Sprintf("%d %s en %s", n, noun, branch)
		if p.HeadCommit != nil && p.HeadCommit.Message != "" {
			title += ": " + firstLine(p.HeadCommit.Message)
		}
		if p.Pusher != nil && p.Pusher.Name != "" {
			actor = p.Pusher.Name
		}
		return model.GitHubEvent{EventType: event, Title: title, Actor: actor, URL: p.Compare}, true
	case "issues":
		verb, ok := issueActions[p.Action]
		if !ok || p.Issue == nil {
			return model.GitHubEvent{}, false
		}
		return model.GitHubEvent{
			EventType: event, Action: p.Action, Actor: actor, URL: p.Issue.HTMLURL,
			Title: fmt.Sprintf("Issue #%d %s: %s", p.Issue.Number, verb, firstLine(p.Issue.Title)),
		}, true
	case "pull_request":
		verb, ok := prActions[p.Action]
		if !ok || p.PullRequest == nil {
			return model.GitHubEvent{}, false
		}
		if p.Action == "closed" && p.PullRequest.Merged {
			verb = "fusionado"
		}
		return model.GitHubEvent{
			EventType: event, Action: p.Action, Actor: actor, URL: p.PullRequest.HTMLURL,
			Title: fmt.Sprintf("PR #%d %s: %s", p.PullRequest.Number, verb, firstLine(p.PullRequest.Title)),
		}, true
	}
	return model.GitHubEvent{}, false
}
