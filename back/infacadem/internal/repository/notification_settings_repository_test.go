package repository

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

// applyMigration ejecuta un archivo real de db/migrations sobre la BD de
// prueba, para que el test cubra el mismo SQL que se aplica en despliegue.
func applyMigration(t *testing.T, exec func(string) error, name string) {
	t.Helper()
	sql, err := os.ReadFile(filepath.Join("..", "..", "db", "migrations", name))
	if err != nil {
		t.Fatalf("leer migración %s: %v", name, err)
	}
	if err := exec(string(sql)); err != nil {
		t.Fatalf("aplicar migración %s: %v", name, err)
	}
}

func TestRepository_NotificationSettings(t *testing.T) {
	pool := repoTestPool(t)
	ctx := context.Background()
	exec := func(sql string) error { _, err := pool.Exec(ctx, sql); return err }
	applyMigration(t, exec, "005_notification_settings.sql")
	// Idempotente: aplicarla dos veces no falla.
	applyMigration(t, exec, "005_notification_settings.sql")

	r := NewNotificationSettingsRepository(pool)
	got, err := r.Get(ctx, repoUserA)
	if err != nil || !got.EvaluationEmailReminders {
		t.Fatalf("sin fila debe ser true: %+v %v", got, err)
	}
	got, err = r.SetEvaluationEmailReminders(ctx, repoUserA, false)
	if err != nil || got.EvaluationEmailReminders {
		t.Fatalf("set false: %+v %v", got, err)
	}
	if got, _ = r.Get(ctx, repoUserA); got.EvaluationEmailReminders {
		t.Fatal("A debe quedar en false")
	}
	if got, _ = r.Get(ctx, repoUserB); !got.EvaluationEmailReminders {
		t.Fatal("B sigue con el valor por defecto")
	}
	got, err = r.SetEvaluationEmailReminders(ctx, repoUserA, true)
	if err != nil || !got.EvaluationEmailReminders {
		t.Fatalf("upsert true: %+v %v", got, err)
	}
	var rows int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM academic.notification_settings`).Scan(&rows); err != nil || rows != 1 {
		t.Fatalf("upsert no debe duplicar filas: %d %v", rows, err)
	}
}
