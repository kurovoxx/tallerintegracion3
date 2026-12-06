package testdb

import (
	"context"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// Las migraciones se encuentran desde cualquier directorio y en orden
// lexicográfico (el mismo de run-local y del gate de CI). Sin BD.
func TestMigrationFiles_OrdenYUbicacion(t *testing.T) {
	files, err := MigrationFiles()
	if err != nil {
		t.Fatal(err)
	}
	if len(files) < 9 {
		t.Fatalf("se esperaban al menos las migraciones 001-009: %d", len(files))
	}
	if !sort.StringsAreSorted(files) {
		t.Fatalf("no están ordenadas: %v", files)
	}
	if got := filepath.Base(files[0]); !strings.HasPrefix(got, "001_") {
		t.Fatalf("la primera debe ser la 001: %s", got)
	}
	for _, f := range files {
		if filepath.Dir(f) != MigrationsDir() || filepath.Ext(f) != ".sql" {
			t.Fatalf("archivo inesperado: %s", f)
		}
	}
}

// Con BD: el schema resultante tiene columnas de migraciones posteriores a
// la 001 (003 semester_count, 009 send_date) y se borra al terminar.
func TestNewPool_AplicaTodasLasMigraciones(t *testing.T) {
	pool := NewPool(t)
	for _, col := range []struct{ table, column string }{
		{"curricula", "semester_count"},            // 003
		{"subject_name_catalog", "name"},           // 004
		{"calendar_events", "event_date"},          // 005
		{"notification_settings", "user_id"},       // 006
		{"evaluation_reminder_items", "send_date"}, // 009
	} {
		var n int
		if err := pool.QueryRow(context.Background(), `
			SELECT count(*) FROM information_schema.columns
			WHERE table_schema = 'academic' AND table_name = $1 AND column_name = $2`, col.table, col.column).Scan(&n); err != nil || n != 1 {
			t.Fatalf("falta academic.%s.%s (n=%d err=%v)", col.table, col.column, n, err)
		}
	}
}

// Con BD: si la base ya tiene el schema academic (p. ej. la de desarrollo),
// el helper no la toca.
func TestNewPoolFromURL_RechazaBaseConSchema(t *testing.T) {
	url := os.Getenv(EnvURL)
	if url == "" {
		t.Skip(EnvURL + " not configured")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()
	if _, err := admin.Exec(ctx, `CREATE SCHEMA academic; CREATE TABLE academic.sentinel (v int); INSERT INTO academic.sentinel VALUES (42)`); err != nil {
		t.Fatalf("preparar base con schema: %v", err)
	}
	defer func() { _, _ = admin.Exec(context.Background(), `DROP SCHEMA IF EXISTS academic CASCADE`) }()

	if _, err := NewPoolFromURL(ctx, t, url); err == nil || !strings.Contains(err.Error(), "ya tiene el schema academic") {
		t.Fatalf("debía rechazar la base: %v", err)
	}
	var v int
	if err := admin.QueryRow(ctx, `SELECT v FROM academic.sentinel`).Scan(&v); err != nil || v != 42 {
		t.Fatalf("los datos existentes no deben tocarse: %d %v", v, err)
	}
}
