package repository

import (
	"context"
	"errors"
	"testing"

	"github.com/google/uuid"
)

func TestTutorConsentRepository_Postgres(t *testing.T) {
	pool := tutorTestPool(t)
	ctx := context.Background()
	if err := VerifyTutorConsentSchema(ctx, pool); err != nil {
		t.Fatalf("migración 010: %v", err)
	}
	repo := NewTutorConsentRepository(pool)
	user, other := uuid.NewString(), uuid.NewString()
	if c, err := repo.Get(ctx, user); c != nil || err != nil {
		t.Fatalf("sin fila: %+v %v", c, err)
	}
	c, err := repo.Grant(ctx, user, "v1")
	if err != nil || c.Version != "v1" || c.RevokedAt != nil || !c.ActiveFor("v1") || c.ActiveFor("v2") {
		t.Fatalf("aceptar: %+v %v", c, err)
	}
	if err := repo.Revoke(ctx, user); err != nil {
		t.Fatal(err)
	}
	if err := repo.Revoke(ctx, user); err != nil { // idempotente
		t.Fatal(err)
	}
	if c, _ := repo.Get(ctx, user); c == nil || c.RevokedAt == nil || c.ActiveFor("v1") {
		t.Fatalf("revocado: %+v", c)
	}
	if c, _ := repo.Grant(ctx, user, "v2"); !c.ActiveFor("v2") || c.RevokedAt != nil {
		t.Fatalf("volver a aceptar un aviso nuevo: %+v", c)
	}
	_, _ = repo.Grant(ctx, other, "v2")

	// Eliminación de cuenta: borra solo lo suyo; luego no puede escribir.
	if _, err := pool.Exec(ctx, `INSERT INTO notes.account_deletion_users (user_id) VALUES ($1) ON CONFLICT DO NOTHING`, user); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_, _ = pool.Exec(context.Background(), `DELETE FROM notes.account_deletion_users WHERE user_id = $1`, user)
		_, _ = pool.Exec(context.Background(), `DELETE FROM notes.ai_attachment_consents WHERE user_id = ANY($1)`, []string{user, other})
	})
	if n, err := repo.DeleteByUser(ctx, user); err != nil || n != 1 {
		t.Fatalf("borrar: %d %v", n, err)
	}
	if c, _ := repo.Get(ctx, user); c != nil {
		t.Fatal("debe quedar borrado")
	}
	if c, _ := repo.Get(ctx, other); c == nil {
		t.Fatal("el de otros se conserva")
	}
	if _, err := repo.Grant(ctx, user, "v2"); !errors.Is(err, ErrTutorConversationGone) {
		t.Fatalf("cuenta en eliminación no escribe: %v", err)
	}
}
