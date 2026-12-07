package repository

import (
	"context"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

// ErrPrerequisiteExists indica que el par (materia, requisito) ya existía.
var ErrPrerequisiteExists = errors.New("prerequisite already exists")

// PrerequisiteRepository es la única capa que toca SQL de
// academic.subject_prerequisites.
type PrerequisiteRepository struct {
	pool *pgxpool.Pool
}

func NewPrerequisiteRepository(pool *pgxpool.Pool) *PrerequisiteRepository {
	return &PrerequisiteRepository{pool: pool}
}

const prerequisiteSelect = `
	SELECT p.id, p.subject_id, p.required_subject_id,
	       rs.name, rs.code, rs.status, p.created_at
	FROM academic.subject_prerequisites p
	JOIN academic.subjects rs ON rs.id = p.required_subject_id
	JOIN academic.subjects s ON s.id = p.subject_id
	JOIN academic.curricula c ON c.id = s.curriculum_id`

func scanPrerequisite(row pgx.Row) (*model.Prerequisite, error) {
	var p model.Prerequisite
	if err := row.Scan(&p.ID, &p.SubjectID, &p.RequiredSubjectID,
		&p.RequiredSubjectName, &p.RequiredSubjectCode, &p.RequiredSubjectState,
		&p.CreatedAt); err != nil {
		return nil, err
	}
	return &p, nil
}

// SubjectCurriculum devuelve la malla de una materia propia; ok=false si no
// existe o es ajena.
func (r *PrerequisiteRepository) SubjectCurriculum(ctx context.Context, subjectID, userID string) (string, bool, error) {
	var curriculumID string
	err := r.pool.QueryRow(ctx, `
		SELECT s.curriculum_id FROM academic.subjects s
		JOIN academic.curricula c ON c.id = s.curriculum_id
		WHERE s.id = $1 AND c.user_id = $2
	`, subjectID, userID).Scan(&curriculumID)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return "", false, nil
		}
		return "", false, fmt.Errorf("subject curriculum: %w", err)
	}
	return curriculumID, true, nil
}

// Create inserta el vinculo y lo devuelve con los datos del ramo requerido.
// Devuelve ErrPrerequisiteExists si el par ya existe.
func (r *PrerequisiteRepository) Create(ctx context.Context, subjectID, requiredSubjectID string) (*model.Prerequisite, error) {
	var id string
	err := r.pool.QueryRow(ctx, `
		INSERT INTO academic.subject_prerequisites (subject_id, required_subject_id)
		VALUES ($1, $2) RETURNING id
	`, subjectID, requiredSubjectID).Scan(&id)
	if err != nil {
		var pgErr *pgconn.PgError
		if errors.As(err, &pgErr) && pgErr.Code == "23505" {
			return nil, ErrPrerequisiteExists
		}
		return nil, fmt.Errorf("create prerequisite: %w", err)
	}
	out, err := scanPrerequisite(r.pool.QueryRow(ctx, prerequisiteSelect+` WHERE p.id = $1`, id))
	if err != nil {
		return nil, fmt.Errorf("read prerequisite: %w", err)
	}
	return out, nil
}

// ListBySubject lista los requisitos de una materia propia.
func (r *PrerequisiteRepository) ListBySubject(ctx context.Context, subjectID, userID string) ([]model.Prerequisite, bool, error) {
	if _, ok, err := r.SubjectCurriculum(ctx, subjectID, userID); err != nil || !ok {
		return nil, false, err
	}
	out, err := r.list(ctx, prerequisiteSelect+` WHERE p.subject_id = $1 AND c.user_id = $2 ORDER BY rs.name`, subjectID, userID)
	return out, err == nil, err
}

// ListByCurriculum lista todos los vinculos de una malla propia.
func (r *PrerequisiteRepository) ListByCurriculum(ctx context.Context, curriculumID, userID string) ([]model.Prerequisite, bool, error) {
	var owned bool
	if err := r.pool.QueryRow(ctx, `
		SELECT EXISTS(SELECT 1 FROM academic.curricula WHERE id = $1 AND user_id = $2)
	`, curriculumID, userID).Scan(&owned); err != nil {
		return nil, false, fmt.Errorf("check curriculum ownership: %w", err)
	}
	if !owned {
		return nil, false, nil
	}
	out, err := r.list(ctx, prerequisiteSelect+` WHERE s.curriculum_id = $1 AND c.user_id = $2 ORDER BY s.name, rs.name`, curriculumID, userID)
	return out, err == nil, err
}

func (r *PrerequisiteRepository) list(ctx context.Context, query string, args ...any) ([]model.Prerequisite, error) {
	rows, err := r.pool.Query(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("list prerequisites: %w", err)
	}
	defer rows.Close()
	out := []model.Prerequisite{}
	for rows.Next() {
		p, err := scanPrerequisite(rows)
		if err != nil {
			return nil, fmt.Errorf("scan prerequisite: %w", err)
		}
		out = append(out, *p)
	}
	return out, rows.Err()
}

// Delete borra un vinculo propio. False si no existe o es ajeno.
func (r *PrerequisiteRepository) Delete(ctx context.Context, id, userID string) (bool, error) {
	tag, err := r.pool.Exec(ctx, `
		DELETE FROM academic.subject_prerequisites p
		USING academic.subjects s, academic.curricula c
		WHERE p.id = $1 AND s.id = p.subject_id
		  AND c.id = s.curriculum_id AND c.user_id = $2
	`, id, userID)
	if err != nil {
		return false, fmt.Errorf("delete prerequisite: %w", err)
	}
	return tag.RowsAffected() > 0, nil
}
