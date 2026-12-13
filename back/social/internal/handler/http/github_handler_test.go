package http

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"
	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/githubapp"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/service"
)

type githubEnv struct {
	router               *gin.Engine
	store                *service.MemoryGitHubStore
	api                  *service.FakeGitHubAPI
	group, admin, member string
}

func newGitHubEnv(t *testing.T, returnURL string) *githubEnv {
	t.Helper()
	gin.SetMode(gin.TestMode)
	e := &githubEnv{
		store: service.NewMemoryGitHubStore(), api: service.NewFakeGitHubAPI(),
		group: uuid.NewString(), admin: uuid.NewString(), member: uuid.NewString(),
	}
	e.store.AddGroup(e.group, e.admin, e.member)
	e.api.Repos[77] = []githubapp.Repo{{ID: 10, FullName: "equipo/proyecto", HTMLURL: "https://github.com/equipo/proyecto", DefaultBranch: "main"}}
	e.api.UserInstall[77] = true
	h := NewGitHubHandler(service.NewGitHubService(e.store, e.api), returnURL)

	r := gin.New()
	protected := r.Group("")
	protected.Use(middleware.NewAuthMiddleware(stubValidator{}).RequireAuth())
	h.RegisterRoutes(protected)
	h.RegisterPublicRoutes(r)
	e.router = r
	return e
}

func (e *githubEnv) do(method, path, user string, body any) *httptest.ResponseRecorder {
	var buf bytes.Buffer
	if body != nil {
		_ = json.NewEncoder(&buf).Encode(body)
	}
	req := httptest.NewRequest(method, path, &buf)
	req.Header.Set("Content-Type", "application/json")
	if user != "" {
		req.Header.Set("Authorization", "Bearer "+user)
	}
	w := httptest.NewRecorder()
	e.router.ServeHTTP(w, req)
	return w
}

func (e *githubEnv) webhook(event, delivery, body, signature string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, "/github/webhook", strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-GitHub-Event", event)
	req.Header.Set("X-GitHub-Delivery", delivery)
	if signature != "" {
		req.Header.Set(githubapp.SignatureHeader, signature)
	}
	w := httptest.NewRecorder()
	e.router.ServeHTTP(w, req)
	return w
}

// connect recorre el flujo real: POST install → callback de GitHub.
func (e *githubEnv) connect(t *testing.T) *httptest.ResponseRecorder {
	t.Helper()
	w := e.do(http.MethodPost, "/groups/"+e.group+"/github/install", e.admin, nil)
	expect(t, w, http.StatusOK)
	installURL, _ := url.Parse(decode(t, w)["install_url"].(string))
	state := installURL.Query().Get("state")
	return e.do(http.MethodGet, "/github/callback?installation_id=77&setup_action=install&code=code-ok&state="+state, "", nil)
}

func TestGitHubRoutes_ConnectAndReadRepository(t *testing.T) {
	e := newGitHubEnv(t, "https://app.example.com/")
	base := "/groups/" + e.group + "/github"

	// Antes de conectar.
	w := e.do(http.MethodGet, base, e.member, nil)
	expect(t, w, http.StatusOK)
	st := decode(t, w)
	if st["configured"] != true || st["connected"] != false || st["repository"] != nil {
		t.Fatalf("status inicial = %v", st)
	}
	expect(t, e.do(http.MethodGet, base+"/commits", e.member, nil), http.StatusNotFound)
	expect(t, e.do(http.MethodPost, base+"/install", e.member, nil), http.StatusForbidden)
	expect(t, e.do(http.MethodGet, base, "", nil), http.StatusUnauthorized)

	// Callback: vuelve al front con el resultado.
	w = e.connect(t)
	expect(t, w, http.StatusFound)
	loc, _ := url.Parse(w.Header().Get("Location"))
	if loc.Host != "app.example.com" || loc.Query().Get("github") != "connected" || loc.Query().Get("group_id") != e.group {
		t.Fatalf("redirect = %s", loc)
	}

	w = e.do(http.MethodGet, base, e.member, nil)
	st = decode(t, w)
	repo, _ := st["repository"].(map[string]any)
	if st["connected"] != true || repo["full_name"] != "equipo/proyecto" {
		t.Fatalf("status conectado = %v", st)
	}

	w = e.do(http.MethodGet, base+"/repositories", e.member, nil)
	expect(t, w, http.StatusOK)
	w = e.do(http.MethodGet, base+"/commits?limit=5", e.member, nil)
	expect(t, w, http.StatusOK)
	if commits := decode(t, w)["commits"].([]any); len(commits) != 1 {
		t.Fatalf("commits = %v", commits)
	}
	w = e.do(http.MethodGet, base+"/issues?state=closed", e.member, nil)
	expect(t, w, http.StatusOK)
	w = e.do(http.MethodGet, base+"/pulls", e.member, nil)
	expect(t, w, http.StatusOK)

	// Crear issue: cualquier miembro; título obligatorio.
	w = e.do(http.MethodPost, base+"/issues", e.member, map[string]string{"title": "Bug en login", "body": "pasos"})
	expect(t, w, http.StatusCreated)
	if issue := decode(t, w)["issue"].(map[string]any); issue["title"] != "Bug en login" {
		t.Fatalf("issue = %v", issue)
	}
	expect(t, e.do(http.MethodPost, base+"/issues", e.member, map[string]string{"title": ""}), http.StatusBadRequest)

	// Elegir repo fuera de la instalación → 422; solo admin.
	expect(t, e.do(http.MethodPut, base+"/repository", e.admin, map[string]string{"full_name": "otro/repo"}), http.StatusUnprocessableEntity)
	expect(t, e.do(http.MethodPut, base+"/repository", e.member, map[string]string{"full_name": "equipo/proyecto"}), http.StatusForbidden)
	expect(t, e.do(http.MethodPut, base+"/repository", e.admin, map[string]string{"full_name": "equipo/proyecto"}), http.StatusOK)

	// Error de GitHub → 502 sin filtrar detalles.
	e.api.FailWith = &githubapp.APIError{Status: 403, Message: "Resource not accessible by integration"}
	w = e.do(http.MethodGet, base+"/commits", e.member, nil)
	expect(t, w, http.StatusBadGateway)
	e.api.FailWith = nil

	expect(t, e.do(http.MethodDelete, base, e.member, nil), http.StatusForbidden)
	expect(t, e.do(http.MethodDelete, base, e.admin, nil), http.StatusNoContent)
	if decode(t, e.do(http.MethodGet, base, e.member, nil))["connected"] != false {
		t.Fatal("debió quedar desconectado")
	}
}

func TestGitHubCallback_RejectsForgedInstallation(t *testing.T) {
	e := newGitHubEnv(t, "")
	w := e.do(http.MethodPost, "/groups/"+e.group+"/github/install", e.admin, nil)
	installURL, _ := url.Parse(decode(t, w)["install_url"].(string))
	state := installURL.Query().Get("state")

	// installation_id manipulado: el usuario no tiene acceso a la 999.
	w = e.do(http.MethodGet, "/github/callback?installation_id=999&code=code-ok&state="+state, "", nil)
	expect(t, w, http.StatusBadRequest)
	if !strings.Contains(w.Body.String(), "not_verified") {
		t.Fatalf("body = %s", w.Body.String())
	}
	if _, ok := e.store.Link(e.group); ok {
		t.Fatal("no debió conectarse")
	}
	// State inventado.
	w = e.do(http.MethodGet, "/github/callback?installation_id=77&code=code-ok&state=xyz", "", nil)
	expect(t, w, http.StatusBadRequest)
	if !strings.Contains(w.Body.String(), "invalid_state") {
		t.Fatalf("body = %s", w.Body.String())
	}
}

func TestGitHubWebhook_SignatureValidation(t *testing.T) {
	e := newGitHubEnv(t, "")
	expect(t, e.connect(t), http.StatusOK)

	body := `{"action":"opened","repository":{"id":10},"sender":{"login":"ana"},"issue":{"number":7,"title":"Error","html_url":"https://github.com/equipo/proyecto/issues/7"}}`
	good := githubapp.Sign([]byte("whsec"), []byte(body))

	// Sin firma, firma con otro secreto o cuerpo alterado → 401.
	expect(t, e.webhook("issues", "d1", body, ""), http.StatusUnauthorized)
	expect(t, e.webhook("issues", "d1", body, githubapp.Sign([]byte("otro"), []byte(body))), http.StatusUnauthorized)
	expect(t, e.webhook("issues", "d1", strings.Replace(body, "Error", "Hack", 1), good), http.StatusUnauthorized)

	w := e.webhook("issues", "d1", body, good)
	expect(t, w, http.StatusOK)
	if decode(t, w)["recorded"] != float64(1) {
		t.Fatalf("respuesta = %s", w.Body.String())
	}
	// Eventos que no interesan → 202.
	star := `{"action":"created","repository":{"id":10}}`
	expect(t, e.webhook("star", "d2", star, githubapp.Sign([]byte("whsec"), []byte(star))), http.StatusAccepted)

	w = e.do(http.MethodGet, "/groups/"+e.group+"/github/events", e.member, nil)
	expect(t, w, http.StatusOK)
	events := decode(t, w)["events"].([]any)
	if len(events) != 1 || events[0].(map[string]any)["title"] != "Issue #7 abierto: Error" {
		t.Fatalf("events = %v", events)
	}
}

func TestGitHubWebhook_NotConfiguredFailsClosed(t *testing.T) {
	gin.SetMode(gin.TestMode)
	h := NewGitHubHandler(service.NewGitHubService(service.NewMemoryGitHubStore(), nil), "")
	r := gin.New()
	h.RegisterPublicRoutes(r)
	body := `{"zen":"x"}`
	req := httptest.NewRequest(http.MethodPost, "/github/webhook", strings.NewReader(body))
	req.Header.Set("X-GitHub-Event", "ping")
	req.Header.Set(githubapp.SignatureHeader, githubapp.Sign(nil, []byte(body)))
	w := httptest.NewRecorder()
	r.ServeHTTP(w, req)
	expect(t, w, http.StatusServiceUnavailable)
}
