// Package testdb prepara bases PostgreSQL de prueba para Academic aplicando
// las MIGRACIONES REALES de back/infacadem/db/migrations, en orden.
//
// Reemplaza los CREATE TABLE copiados a mano en los tests de integración:
// esas copias quedaron desactualizadas (p. ej. sin curricula.semester_count,
// migración 003) y los tests fallaban antes de llegar a sus comprobaciones.
// Con este paquete el esquema de prueba es siempre el mismo que producen
// las migraciones, sin duplicar su contenido.
//
// Solo lo importan archivos _test.go: no forma parte del binario del
// servicio.
//
// Uso: la base indicada por ACADEMIC_TEST_DATABASE_URL debe ser DEDICADA a
// pruebas y no tener el schema academic. Cada test crea el schema con las
// migraciones y lo elimina al terminar (DROP SCHEMA academic CASCADE). Si el
// schema ya existe, el helper se niega a continuar: así nunca toca la base
// de desarrollo de la aplicación. Como varios paquetes comparten el mismo
// schema, la suite se ejecuta con `go test ./... -p 1`.
package testdb

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// EnvURL es la variable con la URL de la base de prueba.
const EnvURL = "ACADEMIC_TEST_DATABASE_URL"

// MigrationsDir devuelve la ruta absoluta de back/infacadem/db/migrations,
// independiente del directorio desde el que se ejecute el test.
func MigrationsDir() string {
	_, file, _, _ := runtime.Caller(0)
	return filepath.Join(filepath.Dir(file), "..", "..", "db", "migrations")
}

// MigrationFiles lista las migraciones *.sql en orden lexicográfico (el
// mismo orden que scripts/validate-migrations.sh y scripts/run-local.sh).
func MigrationFiles() ([]string, error) {
	files, err := filepath.Glob(filepath.Join(MigrationsDir(), "*.sql"))
	if err != nil {
		return nil, err
	}
	if len(files) == 0 {
		return nil, fmt.Errorf("no hay migraciones en %s", MigrationsDir())
	}
	sort.Strings(files)
	return files, nil
}

// ApplyMigrations aplica todas las migraciones reales sobre el pool.
func ApplyMigrations(ctx context.Context, pool *pgxpool.Pool) error {
	files, err := MigrationFiles()
	if err != nil {
		return err
	}
	for _, f := range files {
		sql, err := os.ReadFile(f)
		if err != nil {
			return err
		}
		if _, err := pool.Exec(ctx, string(sql)); err != nil {
			return fmt.Errorf("migración %s: %w", filepath.Base(f), err)
		}
	}
	return nil
}

// NewPool conecta a ACADEMIC_TEST_DATABASE_URL (skip si no está definida),
// comprueba que la base no tenga el schema academic, aplica las migraciones
// reales y registra la limpieza (DROP SCHEMA + Close) al terminar el test.
func NewPool(t testing.TB) *pgxpool.Pool {
	t.Helper()
	url := os.Getenv(EnvURL)
	if url == "" {
		t.Skip(EnvURL + " not configured")
	}
	pool, err := NewPoolFromURL(context.Background(), t, url)
	if err != nil {
		t.Fatal(err)
	}
	return pool
}

// NewPoolFromURL hace lo mismo que NewPool con una URL explícita.
func NewPoolFromURL(ctx context.Context, t testing.TB, url string) (*pgxpool.Pool, error) {
	t.Helper()
	pool, err := pgxpool.New(ctx, url)
	if err != nil {
		return nil, fmt.Errorf("conectar a la base de prueba: %w", err)
	}
	var exists bool
	if err := pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'academic')`).Scan(&exists); err != nil {
		pool.Close()
		return nil, fmt.Errorf("consultar la base de prueba: %w", err)
	}
	if exists {
		pool.Close()
		return nil, fmt.Errorf("la base de %s ya tiene el schema academic: usa una base dedicada y vacía (nunca la de desarrollo)", EnvURL)
	}
	t.Cleanup(func() {
		_, _ = pool.Exec(context.Background(), `DROP SCHEMA IF EXISTS academic CASCADE`)
		pool.Close()
	})
	if err := ApplyMigrations(ctx, pool); err != nil {
		return nil, err
	}
	return pool, nil
}
