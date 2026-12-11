package githubapp

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Repo es la vista mínima de un repositorio que expone la integración.
type Repo struct {
	ID            int64  `json:"id"`
	FullName      string `json:"full_name"`
	HTMLURL       string `json:"html_url"`
	Description   string `json:"description"`
	Private       bool   `json:"private"`
	DefaultBranch string `json:"default_branch"`
}

// Commit resume un commit de la rama por defecto.
type Commit struct {
	SHA     string    `json:"sha"`
	Message string    `json:"message"`
	Author  string    `json:"author"`
	Date    time.Time `json:"date"`
	HTMLURL string    `json:"html_url"`
}

// Issue resume un issue (sin pull requests).
type Issue struct {
	Number    int       `json:"number"`
	Title     string    `json:"title"`
	State     string    `json:"state"`
	Author    string    `json:"author"`
	Comments  int       `json:"comments"`
	Labels    []string  `json:"labels"`
	HTMLURL   string    `json:"html_url"`
	CreatedAt time.Time `json:"created_at"`
}

// PullRequest resume un PR.
type PullRequest struct {
	Number    int       `json:"number"`
	Title     string    `json:"title"`
	State     string    `json:"state"`
	Author    string    `json:"author"`
	Draft     bool      `json:"draft"`
	Merged    bool      `json:"merged"`
	HTMLURL   string    `json:"html_url"`
	CreatedAt time.Time `json:"created_at"`
}

// APIError es una respuesta no-2xx de GitHub.
type APIError struct {
	Status  int
	Message string
}

func (e *APIError) Error() string {
	return fmt.Sprintf("github api %d: %s", e.Status, e.Message)
}

// Client llama a la API de GitHub como la App. Es seguro para uso
// concurrente; cachea tokens de instalación hasta 5 min antes de expirar.
type Client struct {
	cfg  Config
	http *http.Client
	now  func() time.Time

	mu     sync.Mutex
	tokens map[int64]cachedToken
}

type cachedToken struct {
	token     string
	expiresAt time.Time
}

// NewClient crea el cliente. httpClient nil usa uno con timeout de 15 s.
func NewClient(cfg Config, httpClient *http.Client) *Client {
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 15 * time.Second}
	}
	return &Client{cfg: cfg, http: httpClient, now: time.Now, tokens: map[int64]cachedToken{}}
}

// Config devuelve la configuración con la que se creó el cliente.
func (c *Client) Config() Config { return c.cfg }

// do ejecuta una petición y decodifica JSON en out (si no es nil).
func (c *Client) do(req *http.Request, out any) error {
	if req.Header.Get("Accept") == "" {
		req.Header.Set("Accept", "application/vnd.github+json")
	}
	req.Header.Set("X-GitHub-Api-Version", "2022-11-28")
	req.Header.Set("User-Agent", "tallerintegracion3-social")
	res, err := c.http.Do(req)
	if err != nil {
		return fmt.Errorf("github request: %w", err)
	}
	defer res.Body.Close()
	body, err := io.ReadAll(io.LimitReader(res.Body, 8<<20))
	if err != nil {
		return fmt.Errorf("github read body: %w", err)
	}
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		var e struct {
			Message string `json:"message"`
		}
		_ = json.Unmarshal(body, &e)
		if e.Message == "" {
			e.Message = http.StatusText(res.StatusCode)
		}
		return &APIError{Status: res.StatusCode, Message: e.Message}
	}
	if out == nil || len(body) == 0 {
		return nil
	}
	if err := json.Unmarshal(body, out); err != nil {
		return fmt.Errorf("github decode: %w", err)
	}
	return nil
}

// InstallationToken canjea (o reutiliza) el token de una instalación.
func (c *Client) InstallationToken(ctx context.Context, installationID int64) (string, error) {
	now := c.now()
	c.mu.Lock()
	if t, ok := c.tokens[installationID]; ok && now.Before(t.expiresAt.Add(-5*time.Minute)) {
		c.mu.Unlock()
		return t.token, nil
	}
	c.mu.Unlock()

	appJWT, err := AppJWT(c.cfg, now)
	if err != nil {
		return "", err
	}
	endpoint := c.cfg.apiBase() + "/app/installations/" + strconv.FormatInt(installationID, 10) + "/access_tokens"
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("Authorization", "Bearer "+appJWT)
	var out struct {
		Token     string    `json:"token"`
		ExpiresAt time.Time `json:"expires_at"`
	}
	if err := c.do(req, &out); err != nil {
		return "", err
	}
	if out.Token == "" {
		return "", &APIError{Status: http.StatusBadGateway, Message: "empty installation token"}
	}
	c.mu.Lock()
	c.tokens[installationID] = cachedToken{token: out.Token, expiresAt: out.ExpiresAt}
	c.mu.Unlock()
	return out.Token, nil
}

// ForgetInstallation descarta el token cacheado (instalación borrada).
func (c *Client) ForgetInstallation(installationID int64) {
	c.mu.Lock()
	delete(c.tokens, installationID)
	c.mu.Unlock()
}

// installationRequest llama a la API con el token de la instalación.
func (c *Client) installationRequest(ctx context.Context, installationID int64, method, path string, body any, out any) error {
	token, err := c.InstallationToken(ctx, installationID)
	if err != nil {
		return err
	}
	var reader io.Reader
	if body != nil {
		buf, err := json.Marshal(body)
		if err != nil {
			return err
		}
		reader = bytes.NewReader(buf)
	}
	req, err := http.NewRequestWithContext(ctx, method, c.cfg.apiBase()+path, reader)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	return c.do(req, out)
}

// repoPath valida owner/repo y arma /repos/{owner}/{repo}.
func repoPath(fullName string) (string, error) {
	parts := strings.Split(strings.TrimSpace(fullName), "/")
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		return "", fmt.Errorf("invalid repository full name %q", fullName)
	}
	return "/repos/" + url.PathEscape(parts[0]) + "/" + url.PathEscape(parts[1]), nil
}

// InstallationRepos lista los repositorios a los que la instalación da acceso.
func (c *Client) InstallationRepos(ctx context.Context, installationID int64) ([]Repo, error) {
	var out struct {
		Repositories []Repo `json:"repositories"`
	}
	if err := c.installationRequest(ctx, installationID, http.MethodGet, "/installation/repositories?per_page=100", nil, &out); err != nil {
		return nil, err
	}
	return out.Repositories, nil
}

type ghUser struct {
	Login string `json:"login"`
}

// Commits devuelve los últimos commits de la rama por defecto.
func (c *Client) Commits(ctx context.Context, installationID int64, fullName string, limit int) ([]Commit, error) {
	path, err := repoPath(fullName)
	if err != nil {
		return nil, err
	}
	var raw []struct {
		SHA     string `json:"sha"`
		HTMLURL string `json:"html_url"`
		Commit  struct {
			Message string `json:"message"`
			Author  struct {
				Name string    `json:"name"`
				Date time.Time `json:"date"`
			} `json:"author"`
		} `json:"commit"`
		Author *ghUser `json:"author"`
	}
	q := "?per_page=" + strconv.Itoa(clampLimit(limit))
	if err := c.installationRequest(ctx, installationID, http.MethodGet, path+"/commits"+q, nil, &raw); err != nil {
		return nil, err
	}
	out := make([]Commit, 0, len(raw))
	for _, r := range raw {
		author := r.Commit.Author.Name
		if r.Author != nil && r.Author.Login != "" {
			author = r.Author.Login
		}
		out = append(out, Commit{
			SHA:     r.SHA,
			Message: r.Commit.Message,
			Author:  author,
			Date:    r.Commit.Author.Date,
			HTMLURL: r.HTMLURL,
		})
	}
	return out, nil
}

type rawIssue struct {
	Number    int       `json:"number"`
	Title     string    `json:"title"`
	State     string    `json:"state"`
	HTMLURL   string    `json:"html_url"`
	Comments  int       `json:"comments"`
	CreatedAt time.Time `json:"created_at"`
	User      *ghUser   `json:"user"`
	Labels    []struct {
		Name string `json:"name"`
	} `json:"labels"`
	PullRequest *json.RawMessage `json:"pull_request"`
}

func (r rawIssue) toIssue() Issue {
	labels := make([]string, 0, len(r.Labels))
	for _, l := range r.Labels {
		labels = append(labels, l.Name)
	}
	author := ""
	if r.User != nil {
		author = r.User.Login
	}
	return Issue{
		Number: r.Number, Title: r.Title, State: r.State, Author: author,
		Comments: r.Comments, Labels: labels, HTMLURL: r.HTMLURL, CreatedAt: r.CreatedAt,
	}
}

// Issues lista issues (state: open|closed|all). La API de issues también
// devuelve PRs; se filtran para no mostrarlos dos veces.
func (c *Client) Issues(ctx context.Context, installationID int64, fullName, state string, limit int) ([]Issue, error) {
	path, err := repoPath(fullName)
	if err != nil {
		return nil, err
	}
	q := "?state=" + url.QueryEscape(normalizeState(state)) + "&per_page=" + strconv.Itoa(clampLimit(limit))
	var raw []rawIssue
	if err := c.installationRequest(ctx, installationID, http.MethodGet, path+"/issues"+q, nil, &raw); err != nil {
		return nil, err
	}
	out := make([]Issue, 0, len(raw))
	for _, r := range raw {
		if r.PullRequest != nil {
			continue
		}
		out = append(out, r.toIssue())
	}
	return out, nil
}

// PullRequests lista PRs (state: open|closed|all).
func (c *Client) PullRequests(ctx context.Context, installationID int64, fullName, state string, limit int) ([]PullRequest, error) {
	path, err := repoPath(fullName)
	if err != nil {
		return nil, err
	}
	q := "?state=" + url.QueryEscape(normalizeState(state)) + "&per_page=" + strconv.Itoa(clampLimit(limit))
	var raw []struct {
		Number    int        `json:"number"`
		Title     string     `json:"title"`
		State     string     `json:"state"`
		HTMLURL   string     `json:"html_url"`
		Draft     bool       `json:"draft"`
		MergedAt  *time.Time `json:"merged_at"`
		CreatedAt time.Time  `json:"created_at"`
		User      *ghUser    `json:"user"`
	}
	if err := c.installationRequest(ctx, installationID, http.MethodGet, path+"/pulls"+q, nil, &raw); err != nil {
		return nil, err
	}
	out := make([]PullRequest, 0, len(raw))
	for _, r := range raw {
		author := ""
		if r.User != nil {
			author = r.User.Login
		}
		out = append(out, PullRequest{
			Number: r.Number, Title: r.Title, State: r.State, Author: author,
			Draft: r.Draft, Merged: r.MergedAt != nil, HTMLURL: r.HTMLURL, CreatedAt: r.CreatedAt,
		})
	}
	return out, nil
}

// CreateIssue crea un issue en el repositorio (requiere permiso Issues: write).
func (c *Client) CreateIssue(ctx context.Context, installationID int64, fullName, title, body string) (Issue, error) {
	path, err := repoPath(fullName)
	if err != nil {
		return Issue{}, err
	}
	payload := map[string]string{"title": title}
	if body != "" {
		payload["body"] = body
	}
	var raw rawIssue
	if err := c.installationRequest(ctx, installationID, http.MethodPost, path+"/issues", payload, &raw); err != nil {
		return Issue{}, err
	}
	return raw.toIssue(), nil
}

// UserCanAccessInstallation canjea el code OAuth del callback por un token
// de usuario y comprueba que esa persona tenga acceso a installationID.
// Así nadie puede ligar a su grupo una instalación ajena cambiando el
// installation_id del redirect.
func (c *Client) UserCanAccessInstallation(ctx context.Context, code string, installationID int64) (bool, error) {
	if strings.TrimSpace(code) == "" {
		return false, nil
	}
	form := url.Values{
		"client_id":     {c.cfg.ClientID},
		"client_secret": {c.cfg.ClientSecret},
		"code":          {code},
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.cfg.webBase()+"/login/oauth/access_token", strings.NewReader(form.Encode()))
	if err != nil {
		return false, err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	// Sin esto github.com responde form-urlencoded en vez de JSON.
	req.Header.Set("Accept", "application/json")
	var tok struct {
		AccessToken string `json:"access_token"`
		Error       string `json:"error"`
	}
	if err := c.do(req, &tok); err != nil {
		return false, err
	}
	if tok.AccessToken == "" {
		return false, nil
	}
	for page := 1; page <= 10; page++ {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet,
			c.cfg.apiBase()+"/user/installations?per_page=100&page="+strconv.Itoa(page), nil)
		if err != nil {
			return false, err
		}
		req.Header.Set("Authorization", "Bearer "+tok.AccessToken)
		var out struct {
			Installations []struct {
				ID int64 `json:"id"`
			} `json:"installations"`
		}
		if err := c.do(req, &out); err != nil {
			return false, err
		}
		for _, inst := range out.Installations {
			if inst.ID == installationID {
				return true, nil
			}
		}
		if len(out.Installations) < 100 {
			break
		}
	}
	return false, nil
}

func clampLimit(n int) int {
	if n <= 0 || n > 50 {
		return 20
	}
	return n
}

func normalizeState(s string) string {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "closed":
		return "closed"
	case "all":
		return "all"
	default:
		return "open"
	}
}
