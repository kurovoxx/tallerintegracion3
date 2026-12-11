package service

import (
	"context"
	"errors"
	"net/url"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/githubapp"
)

type githubFixture struct {
	svc                  *GitHubService
	store                *MemoryGitHubStore
	api                  *FakeGitHubAPI
	group, admin, member string
	stranger             string
}

func newGitHubFixture() *githubFixture {
	f := &githubFixture{
		store: NewMemoryGitHubStore(), api: NewFakeGitHubAPI(),
		group: uuid.NewString(), admin: uuid.NewString(),
		member: uuid.NewString(), stranger: uuid.NewString(),
	}
	f.store.AddGroup(f.group, f.admin, f.member)
	f.svc = NewGitHubService(f.store, f.api)
	f.api.Repos[77] = []githubapp.Repo{{ID: 10, FullName: "equipo/proyecto", HTMLURL: "https://github.com/equipo/proyecto", DefaultBranch: "main"}}
	f.api.UserInstall[77] = true
	return f
}

// install ejecuta StartInstall + CompleteInstall y devuelve el state usado.
func (f *githubFixture) install(t *testing.T, installationID int64) {
	t.Helper()
	ctx := context.Background()
	raw, err := f.svc.StartInstall(ctx, f.group, f.admin)
	if err != nil {
		t.Fatal(err)
	}
	u, _ := url.Parse(raw)
	gid, err := f.svc.CompleteInstall(ctx, u.Query().Get("state"), installationID, "code-ok", "install")
	if err != nil {
		t.Fatal(err)
	}
	if gid != f.group {
		t.Fatalf("group = %s", gid)
	}
}

func TestGitHubInstallFlowAutoSelectsSingleRepo(t *testing.T) {
	f := newGitHubFixture()
	ctx := context.Background()

	raw, err := f.svc.StartInstall(ctx, f.group, f.admin)
	if err != nil {
		t.Fatal(err)
	}
	u, _ := url.Parse(raw)
	if u.Path != "/apps/apuntes-app/installations/new" || len(u.Query().Get("state")) != 64 {
		t.Fatalf("install url = %s", raw)
	}
	f.install(t, 77)

	st, err := f.svc.Status(ctx, f.group, f.member)
	if err != nil {
		t.Fatal(err)
	}
	if !st.Configured || !st.Connected || st.IsAdmin || st.Repository == nil || st.Repository.FullName != "equipo/proyecto" {
		t.Fatalf("status = %+v", st)
	}
}

func TestGitHubCompleteInstallRejectsBadStateAndForeignInstallations(t *testing.T) {
	f := newGitHubFixture()
	ctx := context.Background()

	if _, err := f.svc.CompleteInstall(ctx, "inventado", 77, "code-ok", "install"); !errors.Is(err, ErrGitHubInvalidState) {
		t.Fatalf("state inventado: %v", err)
	}

	// Un admin no puede ligar una instalación a la que no tiene acceso.
	raw, _ := f.svc.StartInstall(ctx, f.group, f.admin)
	u, _ := url.Parse(raw)
	state := u.Query().Get("state")
	if _, err := f.svc.CompleteInstall(ctx, state, 555, "code-ok", "install"); !errors.Is(err, ErrGitHubInstallNotVerified) {
		t.Fatalf("instalación ajena: %v", err)
	}
	// El state es de un solo uso.
	if _, err := f.svc.CompleteInstall(ctx, state, 77, "code-ok", "install"); !errors.Is(err, ErrGitHubInvalidState) {
		t.Fatalf("state reutilizado: %v", err)
	}
	if _, ok := f.store.Link(f.group); ok {
		t.Fatal("no debió guardarse ninguna conexión")
	}

	// State vencido.
	raw, _ = f.svc.StartInstall(ctx, f.group, f.admin)
	u, _ = url.Parse(raw)
	f.svc.now = func() time.Time { return time.Now().Add(githubStateTTL + time.Minute) }
	if _, err := f.svc.CompleteInstall(ctx, u.Query().Get("state"), 77, "code-ok", "install"); !errors.Is(err, ErrGitHubInvalidState) {
		t.Fatalf("state vencido: %v", err)
	}
	f.svc.now = time.Now

	// Instalación pendiente de aprobación (setup_action=request).
	raw, _ = f.svc.StartInstall(ctx, f.group, f.admin)
	u, _ = url.Parse(raw)
	if _, err := f.svc.CompleteInstall(ctx, u.Query().Get("state"), 0, "", "request"); !errors.Is(err, ErrGitHubInstallPending) {
		t.Fatalf("pendiente: %v", err)
	}
}

func TestGitHubPermissions(t *testing.T) {
	f := newGitHubFixture()
	ctx := context.Background()

	if _, err := f.svc.StartInstall(ctx, f.group, f.member); !errors.Is(err, ErrForbidden) {
		t.Fatalf("member StartInstall: %v", err)
	}
	if _, err := f.svc.Status(ctx, f.group, f.stranger); !errors.Is(err, ErrForbidden) {
		t.Fatalf("extraño Status: %v", err)
	}
	if _, err := f.svc.Status(ctx, uuid.NewString(), f.admin); !errors.Is(err, ErrGroupNotFound) {
		t.Fatalf("grupo inexistente: %v", err)
	}
	if _, err := f.svc.Status(ctx, "no-uuid", f.admin); !errors.Is(err, ErrInvalidGroupID) {
		t.Fatalf("id inválido: %v", err)
	}

	f.install(t, 77)
	if _, err := f.svc.SelectRepository(ctx, f.group, f.member, "equipo/proyecto"); !errors.Is(err, ErrForbidden) {
		t.Fatalf("member SelectRepository: %v", err)
	}
	if err := f.svc.Disconnect(ctx, f.group, f.member); !errors.Is(err, ErrForbidden) {
		t.Fatalf("member Disconnect: %v", err)
	}
	// Miembros sí leen y crean issues.
	if _, err := f.svc.Commits(ctx, f.group, f.member, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := f.svc.CreateIssue(ctx, f.group, f.member, "Bug en login", ""); err != nil {
		t.Fatal(err)
	}
	if _, err := f.svc.Commits(ctx, f.group, f.stranger, 0); !errors.Is(err, ErrForbidden) {
		t.Fatalf("extraño Commits: %v", err)
	}
}

func TestGitHubSelectRepositoryAndData(t *testing.T) {
	f := newGitHubFixture()
	ctx := context.Background()
	f.api.Repos[77] = append(f.api.Repos[77], githubapp.Repo{ID: 11, FullName: "equipo/docs", HTMLURL: "h"})
	f.install(t, 77)

	// Con varios repos no se elige ninguno automáticamente.
	if _, err := f.svc.Commits(ctx, f.group, f.member, 0); !errors.Is(err, ErrGitHubRepoNotSelected) {
		t.Fatalf("sin repo: %v", err)
	}
	if _, err := f.svc.SelectRepository(ctx, f.group, f.admin, "otro/ajeno"); !errors.Is(err, ErrGitHubRepoNotAllowed) {
		t.Fatalf("repo fuera de la instalación: %v", err)
	}
	repo, err := f.svc.SelectRepository(ctx, f.group, f.admin, "Equipo/Docs")
	if err != nil || repo.ID != 11 {
		t.Fatalf("select: %+v %v", repo, err)
	}
	commits, err := f.svc.Commits(ctx, f.group, f.member, 0)
	if err != nil || commits[0].Message != "commit en equipo/docs" {
		t.Fatalf("commits: %+v %v", commits, err)
	}
	if _, err := f.svc.CreateIssue(ctx, f.group, f.member, "   ", ""); !errors.Is(err, ErrGitHubInvalidIssue) {
		t.Fatalf("título vacío: %v", err)
	}
	f.api.FailWith = &githubapp.APIError{Status: 403, Message: "Resource not accessible by integration"}
	if _, err := f.svc.CreateIssue(ctx, f.group, f.member, "Sin permiso", ""); !errors.Is(err, ErrGitHubUpstream) {
		t.Fatalf("upstream: %v", err)
	}
	f.api.FailWith = nil

	if err := f.svc.Disconnect(ctx, f.group, f.admin); err != nil {
		t.Fatal(err)
	}
	if _, err := f.svc.Commits(ctx, f.group, f.member, 0); !errors.Is(err, ErrGitHubNotConnected) {
		t.Fatalf("tras desconectar: %v", err)
	}
}

func TestGitHubNotConfigured(t *testing.T) {
	store := NewMemoryGitHubStore()
	g, admin := uuid.NewString(), uuid.NewString()
	store.AddGroup(g, admin)
	svc := NewGitHubService(store, nil)
	ctx := context.Background()

	st, err := svc.Status(ctx, g, admin)
	if err != nil || st.Configured {
		t.Fatalf("status sin config: %+v %v", st, err)
	}
	if _, err := svc.StartInstall(ctx, g, admin); !errors.Is(err, ErrGitHubNotConfigured) {
		t.Fatalf("StartInstall: %v", err)
	}
	if _, err := svc.HandleWebhook(ctx, "sha256=x", "push", "d", []byte(`{}`)); !errors.Is(err, ErrGitHubNotConfigured) {
		t.Fatalf("webhook sin secreto: %v", err)
	}
}

func signed(body string) (string, []byte) {
	b := []byte(body)
	return githubapp.Sign([]byte("whsec"), b), b
}

func TestGitHubWebhookRecordsEventsForLinkedGroups(t *testing.T) {
	f := newGitHubFixture()
	ctx := context.Background()
	f.install(t, 77)

	// Firma inválida: rechazo sin efectos.
	if _, err := f.svc.HandleWebhook(ctx, "sha256=00", "push", "d0", []byte(`{}`)); !errors.Is(err, ErrGitHubBadSignature) {
		t.Fatalf("firma mala: %v", err)
	}

	sig, body := signed(`{"ref":"refs/heads/main","compare":"https://github.com/equipo/proyecto/compare/a...b",
		"repository":{"id":10,"full_name":"equipo/proyecto"},"sender":{"login":"ana"},"pusher":{"name":"ana"},
		"commits":[{"id":"a"},{"id":"b"}],"head_commit":{"message":"feat: login\n\ndetalle"}}`)
	res, err := f.svc.HandleWebhook(ctx, sig, "push", "d1", body)
	if err != nil || !res.Handled || res.Recorded != 1 {
		t.Fatalf("push: %+v %v", res, err)
	}
	// Reintento de GitHub con el mismo delivery: no se duplica.
	res, _ = f.svc.HandleWebhook(ctx, sig, "push", "d1", body)
	if res.Recorded != 0 {
		t.Fatalf("duplicado registrado: %+v", res)
	}

	sig, body = signed(`{"action":"closed","repository":{"id":10},"sender":{"login":"bob"},
		"pull_request":{"number":4,"title":"Login","html_url":"https://github.com/equipo/proyecto/pull/4","merged":true}}`)
	if _, err := f.svc.HandleWebhook(ctx, sig, "pull_request", "d2", body); err != nil {
		t.Fatal(err)
	}
	sig, body = signed(`{"action":"opened","repository":{"id":10},"sender":{"login":"ana"},
		"issue":{"number":7,"title":"Error al guardar","html_url":"https://github.com/equipo/proyecto/issues/7"}}`)
	if _, err := f.svc.HandleWebhook(ctx, sig, "issues", "d3", body); err != nil {
		t.Fatal(err)
	}
	// Acción irrelevante (labeled) y repo no conectado: aceptados sin registrar.
	sig, body = signed(`{"action":"labeled","repository":{"id":10},"issue":{"number":7,"title":"x"}}`)
	if res, _ := f.svc.HandleWebhook(ctx, sig, "issues", "d4", body); res.Handled {
		t.Fatalf("labeled no debía manejarse: %+v", res)
	}
	sig, body = signed(`{"ref":"refs/heads/main","repository":{"id":999},"commits":[{"id":"a"}]}`)
	if res, _ := f.svc.HandleWebhook(ctx, sig, "push", "d5", body); res.Recorded != 0 {
		t.Fatalf("repo ajeno registrado: %+v", res)
	}

	events, err := f.svc.Events(ctx, f.group, f.member)
	if err != nil {
		t.Fatal(err)
	}
	titles := []string{}
	for _, e := range events {
		titles = append(titles, e.Title)
	}
	want := []string{
		"Issue #7 abierto: Error al guardar",
		"PR #4 fusionado: Login",
		"2 commits en main: feat: login",
	}
	if len(titles) != len(want) {
		t.Fatalf("eventos = %v", titles)
	}
	for i := range want {
		if titles[i] != want[i] {
			t.Fatalf("evento %d = %q, want %q", i, titles[i], want[i])
		}
	}
}

func TestGitHubWebhookInstallationLifecycle(t *testing.T) {
	f := newGitHubFixture()
	ctx := context.Background()
	f.install(t, 77)

	sig, body := signed(`{"action":"removed","installation":{"id":77},"repositories_removed":[{"id":10}]}`)
	if _, err := f.svc.HandleWebhook(ctx, sig, "installation_repositories", "r1", body); err != nil {
		t.Fatal(err)
	}
	link, ok := f.store.Link(f.group)
	if !ok || link.RepoID != 0 || link.InstallationID != 77 {
		t.Fatalf("repo quitado debía limpiarse: %+v", link)
	}

	sig, body = signed(`{"action":"deleted","installation":{"id":77}}`)
	if _, err := f.svc.HandleWebhook(ctx, sig, "installation", "r2", body); err != nil {
		t.Fatal(err)
	}
	if _, ok := f.store.Link(f.group); ok {
		t.Fatal("desinstalar la App debía borrar la conexión")
	}
	if len(f.api.Forgotten) != 1 || f.api.Forgotten[0] != 77 {
		t.Fatalf("token cacheado no descartado: %v", f.api.Forgotten)
	}

	sig, body = signed(`{"zen":"hola"}`)
	if res, err := f.svc.HandleWebhook(ctx, sig, "ping", "", body); err != nil || !res.Handled {
		t.Fatalf("ping: %+v %v", res, err)
	}
	sig, body = signed(`no-json`)
	if _, err := f.svc.HandleWebhook(ctx, sig, "push", "x", body); !errors.Is(err, ErrGitHubBadPayload) {
		t.Fatalf("payload inválido: %v", err)
	}
}
