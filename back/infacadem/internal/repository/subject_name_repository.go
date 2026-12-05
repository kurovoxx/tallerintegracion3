package repository

import (
	"context"

	"github.com/jackc/pgx/v5/pgxpool"
)

// SubjectNameRepository lee los candidatos para recomendar nombres de ramo:
// el catálogo canónico y los nombres que ya usan varios estudiantes.
type SubjectNameRepository struct {
	pool *pgxpool.Pool
}

func NewSubjectNameRepository(pool *pgxpool.Pool) *SubjectNameRepository {
	return &SubjectNameRepository{pool: pool}
}

func (r *SubjectNameRepository) ListCatalogNames(ctx context.Context) ([]string, error) {
	return r.listNames(ctx, `SELECT name FROM academic.subject_name_catalog ORDER BY name`)
}

// ListFrequentSubjectNames agrupa por nombre sin mayúsculas/espacios y solo
// devuelve los usados por minUsers usuarios distintos o más: un nombre que
// escribió un único estudiante nunca se sugiere a otros.
func (r *SubjectNameRepository) ListFrequentSubjectNames(ctx context.Context, minUsers, limit int) ([]string, error) {
	return r.listNames(ctx, `
		SELECT name FROM (
			SELECT min(btrim(s.name)) AS name, count(DISTINCT c.user_id) AS users
			FROM academic.subjects s
			JOIN academic.curricula c ON c.id = s.curriculum_id
			GROUP BY lower(btrim(s.name))
		) t
		WHERE users >= $1
		ORDER BY users DESC, name
		LIMIT $2
	`, minUsers, limit)
}

func (r *SubjectNameRepository) listNames(ctx context.Context, sql string, args ...any) ([]string, error) {
	rows, err := r.pool.Query(ctx, sql, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var names []string
	for rows.Next() {
		var n string
		if err := rows.Scan(&n); err != nil {
			return nil, err
		}
		names = append(names, n)
	}
	return names, rows.Err()
}
