package repository

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/model"
)

// Integración contra Postgres real (requiere la migración 011 aplicada).
// Se omite sin SOCIAL_TEST_DATABASE_URL, igual que el resto de esta carpeta.
func TestIntegrationGitHubRepository(t *testing.T) {
	groups, pool := testRepo(t)
	r := NewGitHubRepository(pool)
	ctx := context.Background()
	admin, member, stranger := uuid.NewString(), uuid.NewString(), uuid.NewString()
	g := newTestGroup(t, groups, admin)
	joinUser(t, groups, g, member)

	// Roles.
	for user, want := range map[string]string{admin: "admin", member: "member", stranger: ""} {
		exists, role, err := r.GroupRole(ctx, g.ID, user)
		if err != nil || !exists || role != want {
			t.Fatalf("GroupRole(%s) = %v %q %v, want %q", user, exists, role, err, want)
		}
	}
	if exists, _, err := r.GroupRole(ctx, uuid.NewString(), admin); err != nil || exists {
		t.Fatalf("grupo inexistente: exists=%v err=%v", exists, err)
	}

	// State de un solo uso y con vencimiento.
	now := time.Now()
	st := model.GitHubInstallState{State: "it-" + uuid.NewString(), GroupID: g.ID, UserID: admin, ExpiresAt: now.Add(time.Minute)}
	if err := r.SaveInstallState(ctx, st); err != nil {
		t.Fatal(err)
	}
	got, ok, err := r.ConsumeInstallState(ctx, st.State, now)
	if err != nil || !ok || got.GroupID != g.ID || got.UserID != admin {
		t.Fatalf("consume = %+v %v %v", got, ok, err)
	}
	if _, ok, _ := r.ConsumeInstallState(ctx, st.State, now); ok {
		t.Fatal("el state debía ser de un solo uso")
	}
	expired := model.GitHubInstallState{State: "it-" + uuid.NewString(), GroupID: g.ID, UserID: admin, ExpiresAt: now.Add(time.Minute)}
	_ = r.SaveInstallState(ctx, expired)
	if _, ok, _ := r.ConsumeInstallState(ctx, expired.State, now.Add(2*time.Minute)); ok {
		t.Fatal("state vencido aceptado")
	}

	// Conexión: alta sin repo, luego con repo, y limpieza por webhooks.
	instID := time.Now().UnixNano()
	repoID := instID + 1
	if err := r.UpsertGitHubLink(ctx, model.GitHubLink{GroupID: g.ID, InstallationID: instID, ConnectedBy: admin}); err != nil {
		t.Fatal(err)
	}
	link, ok, err := r.GetGitHubLink(ctx, g.ID)
	if err != nil || !ok || link.RepoID != 0 || link.InstallationID != instID {
		t.Fatalf("link sin repo = %+v %v %v", link, ok, err)
	}
	link.RepoID, link.RepoFullName, link.RepoHTMLURL, link.DefaultBranch = repoID, "equipo/proyecto", "https://github.com/equipo/proyecto", "main"
	if err := r.UpsertGitHubLink(ctx, link); err != nil {
		t.Fatal(err)
	}
	if ids, err := r.GroupsForRepo(ctx, repoID); err != nil || len(ids) != 1 || ids[0] != g.ID {
		t.Fatalf("GroupsForRepo = %v %v", ids, err)
	}

	// Eventos con deduplicación por delivery.
	ev := model.GitHubEvent{GroupID: g.ID, DeliveryID: "it-" + uuid.NewString(), EventType: "push", Title: "1 commit en main", Actor: "ana"}
	if ins, err := r.InsertGitHubEvent(ctx, ev); err != nil || !ins {
		t.Fatalf("insert = %v %v", ins, err)
	}
	if ins, err := r.InsertGitHubEvent(ctx, ev); err != nil || ins {
		t.Fatalf("duplicado = %v %v", ins, err)
	}
	events, err := r.ListGitHubEvents(ctx, g.ID, 10)
	if err != nil || len(events) != 1 || events[0].Title != ev.Title || events[0].Action != "" {
		t.Fatalf("events = %+v %v", events, err)
	}

	if err := r.ClearRepoForInstallation(ctx, instID, []int64{repoID}); err != nil {
		t.Fatal(err)
	}
	link, _, _ = r.GetGitHubLink(ctx, g.ID)
	if link.RepoID != 0 || link.RepoFullName != "" {
		t.Fatalf("repo no limpiado: %+v", link)
	}
	if n, err := r.DeleteLinksByInstallation(ctx, instID); err != nil || n != 1 {
		t.Fatalf("delete by installation = %d %v", n, err)
	}
	if _, ok, _ := r.GetGitHubLink(ctx, g.ID); ok {
		t.Fatal("la conexión debía borrarse")
	}
}
