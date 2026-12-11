package githubapp

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

func testKey(t *testing.T) *rsa.PrivateKey {
	t.Helper()
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	return key
}

func TestVerifySignature(t *testing.T) {
	secret := []byte("s3cr3t")
	body := []byte(`{"zen":"Keep it logically awesome."}`)
	good := Sign(secret, body)

	if !VerifySignature(secret, body, good) {
		t.Fatal("firma válida rechazada")
	}
	cases := map[string]struct {
		secret []byte
		body   []byte
		header string
	}{
		"cuerpo alterado":   {secret, []byte(`{"zen":"x"}`), good},
		"otro secreto":      {[]byte("otro"), body, good},
		"secreto vacío":     {nil, body, Sign(nil, body)},
		"sin prefijo":       {secret, body, strings.TrimPrefix(good, "sha256=")},
		"sha1 heredado":     {secret, body, "sha1=" + strings.TrimPrefix(good, "sha256=")},
		"hex inválido":      {secret, body, "sha256=zz"},
		"longitud distinta": {secret, body, good[:len(good)-2]},
		"vacía":             {secret, body, ""},
	}
	for name, tc := range cases {
		if VerifySignature(tc.secret, tc.body, tc.header) {
			t.Errorf("%s: debió rechazarse", name)
		}
	}
}

func TestSignMatchesGitHubDocsExample(t *testing.T) {
	// Ejemplo de la documentación de GitHub ("Validating webhook deliveries").
	got := Sign([]byte("It's a Secret to Everybody"), []byte("Hello, World!"))
	want := "sha256=757107ea0eb2509fc211221cce984b8a37570b6d7586c22c46f4379c8b043e17"
	if got != want {
		t.Fatalf("firma = %s, want %s", got, want)
	}
}

func TestParsePrivateKey(t *testing.T) {
	key := testKey(t)
	pkcs1 := string(pem.EncodeToMemory(&pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(key)}))
	der, _ := x509.MarshalPKCS8PrivateKey(key)
	pkcs8 := string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}))

	for name, raw := range map[string]string{
		"pkcs1":            pkcs1,
		"pkcs8":            pkcs8,
		"una sola línea":   strings.ReplaceAll(pkcs1, "\n", `\n`),
		"espacios al lado": "  \n" + pkcs1 + "\n ",
	} {
		got, err := ParsePrivateKey(raw)
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if got.N.Cmp(key.N) != 0 {
			t.Fatalf("%s: clave distinta", name)
		}
	}
	if _, err := ParsePrivateKey("no es pem"); !errors.Is(err, ErrInvalidPrivateKey) {
		t.Fatalf("err = %v", err)
	}
}

func TestAppJWT(t *testing.T) {
	key := testKey(t)
	now := time.Date(2026, 12, 10, 12, 0, 0, 0, time.UTC)
	signed, err := AppJWT(Config{AppID: 4242, PrivateKey: key}, now)
	if err != nil {
		t.Fatal(err)
	}
	claims := jwt.RegisteredClaims{}
	_, err = jwt.ParseWithClaims(signed, &claims, func(tok *jwt.Token) (any, error) {
		if tok.Method != jwt.SigningMethodRS256 {
			t.Fatalf("alg = %v", tok.Method)
		}
		return &key.PublicKey, nil
	}, jwt.WithTimeFunc(func() time.Time { return now }))
	if err != nil {
		t.Fatal(err)
	}
	if claims.Issuer != "4242" {
		t.Fatalf("iss = %q", claims.Issuer)
	}
	if got := claims.IssuedAt.Time; !got.Equal(now.Add(-time.Minute)) {
		t.Fatalf("iat = %v", got)
	}
	if got := claims.ExpiresAt.Sub(claims.IssuedAt.Time); got > 10*time.Minute {
		t.Fatalf("vida del JWT %v > 10 min", got)
	}
	if _, err := AppJWT(Config{}, now); !errors.Is(err, ErrNotConfigured) {
		t.Fatalf("err = %v", err)
	}
}

func TestConfigReadyAndInstallURL(t *testing.T) {
	cfg := Config{AppID: 1, Slug: "apuntes app", ClientID: "c", ClientSecret: "s", WebhookSecret: "w", PrivateKey: testKey(t)}
	if !cfg.Ready() {
		t.Fatal("config completa debería estar lista")
	}
	partial := cfg
	partial.WebhookSecret = ""
	if partial.Ready() {
		t.Fatal("sin secreto de webhook no debe estar lista")
	}
	got := cfg.InstallURL("abc&x=1")
	want := "https://github.com/apps/apuntes%20app/installations/new?state=abc%26x%3D1"
	if got != want {
		t.Fatalf("InstallURL = %s", got)
	}
}

// fakeGitHub simula los endpoints usados por Client.
type fakeGitHub struct {
	t           *testing.T
	key         *rsa.PrivateKey
	tokenCalls  atomic.Int32
	createdBody map[string]string
}

func (f *fakeGitHub) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /app/installations/77/access_tokens", func(w http.ResponseWriter, r *http.Request) {
		f.tokenCalls.Add(1)
		raw := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		if _, err := jwt.Parse(raw, func(*jwt.Token) (any, error) { return &f.key.PublicKey, nil }); err != nil {
			http.Error(w, `{"message":"bad jwt"}`, http.StatusUnauthorized)
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"token": "inst-token", "expires_at": time.Now().Add(time.Hour).UTC().Format(time.RFC3339),
		})
	})
	requireInstToken := func(w http.ResponseWriter, r *http.Request) bool {
		if r.Header.Get("Authorization") != "Bearer inst-token" {
			http.Error(w, `{"message":"Bad credentials"}`, http.StatusUnauthorized)
			return false
		}
		return true
	}
	mux.HandleFunc("GET /installation/repositories", func(w http.ResponseWriter, r *http.Request) {
		if !requireInstToken(w, r) {
			return
		}
		_, _ = io.WriteString(w, `{"total_count":1,"repositories":[{"id":10,"full_name":"equipo/proyecto","html_url":"https://github.com/equipo/proyecto","private":true,"default_branch":"main"}]}`)
	})
	mux.HandleFunc("GET /repos/equipo/proyecto/commits", func(w http.ResponseWriter, r *http.Request) {
		if !requireInstToken(w, r) {
			return
		}
		if r.URL.Query().Get("per_page") != "5" {
			f.t.Errorf("per_page = %s", r.URL.Query().Get("per_page"))
		}
		_, _ = io.WriteString(w, `[
			{"sha":"abc","html_url":"https://github.com/equipo/proyecto/commit/abc","commit":{"message":"feat: algo\n\ncuerpo","author":{"name":"Ana","date":"2026-12-01T10:00:00Z"}},"author":{"login":"ana-gh"}},
			{"sha":"def","html_url":"u","commit":{"message":"fix","author":{"name":"Sin cuenta","date":"2026-12-02T10:00:00Z"}},"author":null}
		]`)
	})
	mux.HandleFunc("GET /repos/equipo/proyecto/issues", func(w http.ResponseWriter, r *http.Request) {
		if !requireInstToken(w, r) {
			return
		}
		if r.URL.Query().Get("state") != "closed" {
			f.t.Errorf("state = %s", r.URL.Query().Get("state"))
		}
		_, _ = io.WriteString(w, `[
			{"number":1,"title":"Bug","state":"closed","html_url":"i1","comments":2,"created_at":"2026-12-01T00:00:00Z","user":{"login":"ana"},"labels":[{"name":"bug"}]},
			{"number":2,"title":"Un PR","state":"closed","html_url":"p2","created_at":"2026-12-01T00:00:00Z","user":{"login":"ana"},"pull_request":{"url":"x"}}
		]`)
	})
	mux.HandleFunc("GET /repos/equipo/proyecto/pulls", func(w http.ResponseWriter, r *http.Request) {
		if !requireInstToken(w, r) {
			return
		}
		_, _ = io.WriteString(w, `[{"number":3,"title":"Feature","state":"closed","html_url":"p3","draft":false,"merged_at":"2026-12-03T00:00:00Z","created_at":"2026-12-01T00:00:00Z","user":{"login":"bob"}}]`)
	})
	mux.HandleFunc("POST /repos/equipo/proyecto/issues", func(w http.ResponseWriter, r *http.Request) {
		if !requireInstToken(w, r) {
			return
		}
		_ = json.NewDecoder(r.Body).Decode(&f.createdBody)
		w.WriteHeader(http.StatusCreated)
		_, _ = io.WriteString(w, `{"number":9,"title":"Nuevo","state":"open","html_url":"i9","created_at":"2026-12-04T00:00:00Z","user":{"login":"apuntes[bot]"}}`)
	})
	mux.HandleFunc("GET /repos/equipo/privado/commits", func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, `{"message":"Not Found"}`, http.StatusNotFound)
	})
	// OAuth de la App (verificación de quién instaló).
	mux.HandleFunc("POST /login/oauth/access_token", func(w http.ResponseWriter, r *http.Request) {
		_ = r.ParseForm()
		if r.Header.Get("Accept") != "application/json" {
			f.t.Errorf("OAuth Accept = %q", r.Header.Get("Accept"))
		}
		if r.Form.Get("client_id") != "cid" || r.Form.Get("client_secret") != "csecret" {
			_, _ = io.WriteString(w, `{"error":"incorrect_client_credentials"}`)
			return
		}
		if r.Form.Get("code") != "buen-code" {
			_, _ = io.WriteString(w, `{"error":"bad_verification_code"}`)
			return
		}
		_, _ = io.WriteString(w, `{"access_token":"user-token","token_type":"bearer"}`)
	})
	mux.HandleFunc("GET /user/installations", func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer user-token" {
			http.Error(w, `{"message":"Bad credentials"}`, http.StatusUnauthorized)
			return
		}
		_, _ = io.WriteString(w, `{"total_count":2,"installations":[{"id":5},{"id":77}]}`)
	})
	return mux
}

func newTestClient(t *testing.T) (*Client, *fakeGitHub) {
	t.Helper()
	f := &fakeGitHub{t: t, key: testKey(t)}
	srv := httptest.NewServer(f.handler())
	t.Cleanup(srv.Close)
	cfg := Config{
		AppID: 1, Slug: "apuntes", ClientID: "cid", ClientSecret: "csecret",
		WebhookSecret: "w", PrivateKey: f.key, APIBaseURL: srv.URL, WebBaseURL: srv.URL,
	}
	return NewClient(cfg, srv.Client()), f
}

func TestClientReadsRepositoryData(t *testing.T) {
	c, f := newTestClient(t)
	ctx := context.Background()

	repos, err := c.InstallationRepos(ctx, 77)
	if err != nil {
		t.Fatal(err)
	}
	if len(repos) != 1 || repos[0].FullName != "equipo/proyecto" || repos[0].DefaultBranch != "main" || !repos[0].Private {
		t.Fatalf("repos = %+v", repos)
	}

	commits, err := c.Commits(ctx, 77, "equipo/proyecto", 5)
	if err != nil {
		t.Fatal(err)
	}
	if len(commits) != 2 || commits[0].Author != "ana-gh" || commits[1].Author != "Sin cuenta" {
		t.Fatalf("commits = %+v", commits)
	}

	issues, err := c.Issues(ctx, 77, "equipo/proyecto", "closed", 0)
	if err != nil {
		t.Fatal(err)
	}
	if len(issues) != 1 || issues[0].Number != 1 || issues[0].Labels[0] != "bug" {
		t.Fatalf("los PR deben filtrarse de issues: %+v", issues)
	}

	pulls, err := c.PullRequests(ctx, 77, "equipo/proyecto", "all", 0)
	if err != nil {
		t.Fatal(err)
	}
	if len(pulls) != 1 || !pulls[0].Merged || pulls[0].Author != "bob" {
		t.Fatalf("pulls = %+v", pulls)
	}

	// El token de instalación se canjea una sola vez y se reutiliza.
	if n := f.tokenCalls.Load(); n != 1 {
		t.Fatalf("token canjeado %d veces, want 1", n)
	}
	c.ForgetInstallation(77)
	if _, err := c.InstallationRepos(ctx, 77); err != nil {
		t.Fatal(err)
	}
	if n := f.tokenCalls.Load(); n != 2 {
		t.Fatalf("tras ForgetInstallation debía canjear de nuevo (%d)", n)
	}
}

func TestClientCreateIssue(t *testing.T) {
	c, f := newTestClient(t)
	issue, err := c.CreateIssue(context.Background(), 77, "equipo/proyecto", "Nuevo", "Detalle")
	if err != nil {
		t.Fatal(err)
	}
	if issue.Number != 9 || issue.State != "open" {
		t.Fatalf("issue = %+v", issue)
	}
	if f.createdBody["title"] != "Nuevo" || f.createdBody["body"] != "Detalle" {
		t.Fatalf("payload = %v", f.createdBody)
	}
}

func TestClientErrorsAndValidation(t *testing.T) {
	c, _ := newTestClient(t)
	ctx := context.Background()
	_, err := c.Commits(ctx, 77, "equipo/privado", 0)
	var apiErr *APIError
	if !errors.As(err, &apiErr) || apiErr.Status != http.StatusNotFound || apiErr.Message != "Not Found" {
		t.Fatalf("err = %v", err)
	}
	for _, bad := range []string{"", "sin-barra", "a/b/c", "/repo", "owner/"} {
		if _, err := c.Commits(ctx, 77, bad, 0); err == nil {
			t.Errorf("full name %q debió rechazarse", bad)
		}
	}
	// Instalación inexistente para el JWT de la App.
	if _, err := c.InstallationRepos(ctx, 999); err == nil {
		t.Fatal("instalación desconocida debió fallar")
	}
}

func TestUserCanAccessInstallation(t *testing.T) {
	c, _ := newTestClient(t)
	ctx := context.Background()
	ok, err := c.UserCanAccessInstallation(ctx, "buen-code", 77)
	if err != nil || !ok {
		t.Fatalf("acceso legítimo: ok=%v err=%v", ok, err)
	}
	ok, err = c.UserCanAccessInstallation(ctx, "buen-code", 12345)
	if err != nil || ok {
		t.Fatalf("instalación ajena debe rechazarse: ok=%v err=%v", ok, err)
	}
	ok, err = c.UserCanAccessInstallation(ctx, "code-falso", 77)
	if err != nil || ok {
		t.Fatalf("code inválido debe rechazarse: ok=%v err=%v", ok, err)
	}
	ok, _ = c.UserCanAccessInstallation(ctx, "", 77)
	if ok {
		t.Fatal("sin code no hay verificación")
	}
}

func TestInstallURLUsesWebBase(t *testing.T) {
	cfg := Config{Slug: "x", WebBaseURL: "https://ghe.example.com/"}
	u, err := url.Parse(cfg.InstallURL("st"))
	if err != nil || u.Host != "ghe.example.com" || u.Query().Get("state") != "st" {
		t.Fatalf("url = %v err = %v", u, err)
	}
}
