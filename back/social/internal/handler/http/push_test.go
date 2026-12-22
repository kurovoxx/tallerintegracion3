package http

import (
	"context"
	"net/http"
	"os"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"
	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/repository"
)

func pushRouter(repo repository.PushRepository, enabled bool) *gin.Engine {
	gin.SetMode(gin.TestMode)
	r := gin.New()
	protected := r.Group("")
	protected.Use(middleware.NewAuthMiddleware(stubValidator{}).RequireAuth())
	RegisterPushRoutes(protected, repo, enabled)
	return r
}

func TestPushDevice_Validacion(t *testing.T) {
	r := pushRouter(repository.PushRepository{}, true)
	valid := map[string]any{"token": strings.Repeat("a", 40)}
	expect(t, doMartinReq(r, http.MethodPut, "/push/device", "", valid), http.StatusUnauthorized)
	for _, token := range []string{"", "corto", strings.Repeat("a", 2049), strings.Repeat("a", 30) + "\n<x>"} {
		for _, method := range []string{http.MethodPut, http.MethodDelete} {
			expect(t, doMartinReq(r, method, "/push/device", "u", map[string]any{"token": token}), http.StatusBadRequest)
		}
	}
	// Sin FCM configurado la app debe quedarse con los avisos locales.
	expect(t, doMartinReq(pushRouter(repository.PushRepository{}, false), http.MethodPut, "/push/device", "u", valid), http.StatusServiceUnavailable)
}

func TestPushPG_RegistroYBaja(t *testing.T) {
	dsn := os.Getenv("SOCIAL_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("SOCIAL_TEST_DATABASE_URL no definida: se omite el test de integración")
	}
	ctx := context.Background()
	pool, err := repository.NewPool(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	user := uuid.NewString()
	if _, err := pool.Exec(ctx, `INSERT INTO identity.users(id,email,password_hash) VALUES($1,$2,'x')`, user, user+"@example.test"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = pool.Exec(ctx, `DELETE FROM identity.users WHERE id=$1`, user) })
	devices := func() (n int) {
		if err := pool.QueryRow(ctx, `SELECT count(*) FROM social.push_devices WHERE user_id=$1`, user).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}

	repo := repository.PushRepository{Pool: pool}
	body := map[string]any{"token": "it-" + uuid.NewString()}
	for range 2 { // registrar es idempotente
		expect(t, doMartinReq(pushRouter(repo, true), http.MethodPut, "/push/device", user, body), http.StatusNoContent)
	}
	if n := devices(); n != 1 {
		t.Fatalf("dispositivos = %d, se esperaba 1", n)
	}
	// Otra persona no puede dar de baja un dispositivo ajeno.
	expect(t, doMartinReq(pushRouter(repo, true), http.MethodDelete, "/push/device", uuid.NewString(), body), http.StatusNoContent)
	if n := devices(); n != 1 {
		t.Fatalf("la baja ajena eliminó el dispositivo")
	}
	// La baja funciona aunque FCM se haya desactivado después.
	expect(t, doMartinReq(pushRouter(repo, false), http.MethodDelete, "/push/device", user, body), http.StatusNoContent)
	if n := devices(); n != 0 {
		t.Fatalf("dispositivos = %d tras la baja", n)
	}
}
