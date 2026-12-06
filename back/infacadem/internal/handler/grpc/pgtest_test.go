package grpc

import (
	"context"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/testdb"
)

// newTestPool conecta a una BD de prueba dedicada y vacía, crea el schema
// academic aplicando las migraciones reales (internal/testdb) y lo limpia al
// terminar. Falla si el schema ya existe: nunca tocar la BD de desarrollo.
// Nota: el paquete service usa la misma BD y el mismo schema en sus tests
// de integración; con ACADEMIC_TEST_DATABASE_URL fijada, correr el suite
// completo con -p 1 para no crear el schema en paralelo desde dos paquetes.
func newTestPool(ctx context.Context, t *testing.T, url string) (*pgxpool.Pool, error) {
	t.Helper()
	pool, err := testdb.NewPoolFromURL(ctx, t, url)
	if err != nil {
		t.Fatalf("base de prueba: %v", err)
		return nil, err
	}
	return pool, nil
}
