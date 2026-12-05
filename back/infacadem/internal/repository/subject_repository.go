package repository

import (
	"context"
	"errors"
	"fmt"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

// SubjectRepository es la única capa que toca SQL de academic.subjects.
// La propiedad se resuelve vía JOIN a academic.curricula (user_id):
// recurso ajeno = invisible (nil), nunca error distinguible.
type SubjectRepository struct {
	pool *pgxpool.Pool
}

func NewSubjectRepository(pool *pgxpool.Pool) *SubjectRepository {
	return &SubjectRepository{pool: pool}
}

// SubjectCounts agrega conteos por malla para el overview.
type SubjectCounts struct {
	Total      int
	Approved   int
	InProgress int
}

// CountsByCurricula cuenta materias por malla propia en UNA query
// (GROUP BY + FILTER, sin N+1). Mallas sin materias no aparecen
// (el service las completa con ceros).
func (r *SubjectRepository) CountsByCurricula(ctx context.Context, userID string) (map[string]SubjectCounts, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT s.curriculum_id,
		       count(*),
		       count(*) FILTER (WHERE s.status = 'approved'),
		       count(*) FILTER (WHERE s.status = 'in_progress')
		FROM academic.subjects s
		JOIN academic.curricula c ON c.id = s.curriculum_id
		WHERE c.user_id = $1
		GROUP BY s.curriculum_id
	`, userID)
	if err != nil {
		return nil, fmt.Errorf("count subjects: %w", err)
	}
	defer rows.Close()
	out := make(map[string]SubjectCounts)
	for rows.Next() {
		var id string
		var c SubjectCounts
		if err := rows.Scan(&id, &c.Total, &c.Approved, &c.InProgress); err != nil {
			return nil, fmt.Errorf("count subjects: %w", err)
		}
		out[id] = c
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("count subjects: %w", err)
	}
	return out, nil
}

// SubjectCreate agrupa los campos de alta (name + opcionales).
type SubjectCreate struct {
	Name                 string
	Code                 *string
	Professor            *string
	Room                 *string
	Semester             *int
	Credits              *int
	TotalClasses         *int
	MinAttendancePct     *float64
	AverageDecimalPlaces int
	Status               string
}

// SubjectPatch agrupa actualización parcial (nil = no tocar).
type SubjectPatch struct {
	Name                 *string
	Code                 *string
	Professor            *string
	Room                 *string
	Semester             *int
	Credits              *int
	TotalClasses         *int
	MinAttendancePct     *float64
	AverageDecimalPlaces *int
	Status               *string
	// ClearSemester/ClearCredits/ClearTotalClasses/ClearAttendance piden
	// NULL explícito (el service los deriva de "" o null JSON).
	ClearSemester     bool
	ClearCredits      bool
	ClearTotalClasses bool
	ClearAttendance   bool
	// ClearCode/ClearProfessor/ClearRoom piden NULL explícito en los
	// varchar nuevos (el service los deriva de "" JSON).
	ClearCode      bool
	ClearProfessor bool
	ClearRoom      bool
}

const subjectColumns = `id, curriculum_id, name, code, professor, room, semester, credits, total_classes, min_attendance_pct, average_decimal_places, status`

func scanSubject(row pgx.Row) (*model.Subject, error) {
	var s model.Subject
	if err := row.Scan(&s.ID, &s.CurriculumID, &s.Name, &s.Code, &s.Professor,
		&s.Room, &s.Semester, &s.Credits, &s.TotalClasses, &s.MinAttendancePct,
		&s.AverageDecimalPlaces, &s.Status); err != nil {
		return nil, err
	}
	return &s, nil
}

// Create inserta una materia solo si la malla es propia (atómico vía
// INSERT..SELECT..WHERE); nil si la malla no existe o es ajena.
func (r *SubjectRepository) Create(ctx context.Context, userID, curriculumID string, in SubjectCreate) (*model.Subject, error) {
	var code, prof, room, sem, cred, tot any
	if in.Code != nil {
		code = *in.Code
	}
	if in.Professor != nil {
		prof = *in.Professor
	}
	if in.Room != nil {
		room = *in.Room
	}
	if in.Semester != nil {
		sem = *in.Semester
	}
	if in.Credits != nil {
		cred = *in.Credits
	}
	if in.TotalClasses != nil {
		tot = *in.TotalClasses
	}
	var att any
	if in.MinAttendancePct != nil {
		att = *in.MinAttendancePct
	}
	s, err := scanSubject(r.pool.QueryRow(ctx, `
		INSERT INTO academic.subjects (curriculum_id, name, code, professor, room, semester, credits, total_classes, min_attendance_pct, average_decimal_places, status)
		SELECT $1::uuid, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12
		WHERE EXISTS (SELECT 1 FROM academic.curricula WHERE id = $1::uuid AND user_id = $2)
		RETURNING `+subjectColumns+`
	`, curriculumID, userID, in.Name, code, prof, room, sem, cred, tot, att, in.AverageDecimalPlaces, in.Status))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, nil
		}
		return nil, fmt.Errorf("create subject: %w", err)
	}
	return s, nil
}

// GetByID retorna la materia solo si su malla es propia.
func (r *SubjectRepository) GetByID(ctx context.Context, id, userID string) (*model.Subject, error) {
	s, err := scanSubject(r.pool.QueryRow(ctx, `
		SELECT s.`+strings.ReplaceAll(subjectColumns, ", ", ", s.")+`
		FROM academic.subjects s
		JOIN academic.curricula c ON c.id = s.curriculum_id
		WHERE s.id = $1 AND c.user_id = $2
	`, id, userID))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, nil
		}
		return nil, fmt.Errorf("get subject: %w", err)
	}
	return s, nil
}

// ListByCurriculum lista las materias si la malla es propia.
// owned=false si la malla no existe o es ajena (service → 404).
func (r *SubjectRepository) ListByCurriculum(ctx context.Context, curriculumID, userID string) (list []model.Subject, owned bool, err error) {
	var exists bool
	if err := r.pool.QueryRow(ctx, `
		SELECT EXISTS(SELECT 1 FROM academic.curricula WHERE id = $1 AND user_id = $2)
	`, curriculumID, userID).Scan(&exists); err != nil {
		return nil, false, fmt.Errorf("check curriculum ownership: %w", err)
	}
	if !exists {
		return nil, false, nil
	}
	rows, err := r.pool.Query(ctx, `
		SELECT s.`+strings.ReplaceAll(subjectColumns, ", ", ", s.")+`,
		       COALESCE(cc.done_count, 0)::int,
		       COALESCE(cc.total_count, 0)::int,
		       COALESCE(gg.grades_count, 0)::int,
		       COALESCE(gg.graded_weight, 0)::double precision
		FROM academic.subjects s
		LEFT JOIN LATERAL (
			SELECT count(*)::int AS total_count,
			       count(*) FILTER (WHERE c.done)::int AS done_count
			FROM academic.contents c
			WHERE c.subject_id = s.id
		) cc ON true
		LEFT JOIN LATERAL (
			SELECT count(*)::int AS grades_count,
			       COALESCE(sum(
			           CASE
			               WHEN ch.child_count = 0 THEN
			                   CASE WHEN g.score IS NOT NULL THEN g.weight ELSE 0 END
			               WHEN ch.weight_sum > 0 THEN
			                   g.weight * (ch.graded_weight / ch.weight_sum)
			               WHEN g.score IS NOT NULL THEN g.weight
			               ELSE 0
			           END
			       ), 0)::double precision AS graded_weight
			FROM academic.grades g
			LEFT JOIN LATERAL (
				SELECT count(*)::int AS child_count,
				       COALESCE(sum(c.weight), 0) AS weight_sum,
				       COALESCE(sum(c.weight) FILTER (WHERE c.score IS NOT NULL), 0) AS graded_weight
				FROM academic.grades c
				WHERE c.parent_grade_id = g.id
			) ch ON true
			WHERE g.subject_id = s.id AND g.parent_grade_id IS NULL
		) gg ON true
		WHERE s.curriculum_id = $1
		ORDER BY s.name ASC, s.id ASC
	`, curriculumID)
	if err != nil {
		return nil, true, fmt.Errorf("list subjects: %w", err)
	}
	defer rows.Close()
	out := make([]model.Subject, 0)
	for rows.Next() {
		var s model.Subject
		if err := rows.Scan(&s.ID, &s.CurriculumID, &s.Name, &s.Code, &s.Professor,
			&s.Room, &s.Semester, &s.Credits, &s.TotalClasses, &s.MinAttendancePct,
			&s.AverageDecimalPlaces, &s.Status, &s.ContentDone, &s.ContentTotal,
			&s.GradesCount, &s.GradedWeight); err != nil {
			return nil, true, fmt.Errorf("list subjects: %w", err)
		}
		out = append(out, s)
	}
	if err := rows.Err(); err != nil {
		return nil, true, fmt.Errorf("list subjects: %w", err)
	}
	return out, true, nil
}

// Update aplica PATCH parcial solo si la malla es propia; nil si no existe o es ajena.
func (r *SubjectRepository) Update(ctx context.Context, id, userID string, p SubjectPatch) (*model.Subject, error) {
	set := make([]string, 0, 7)
	args := []any{id, userID}
	add := func(expr string, v any) {
		args = append(args, v)
		set = append(set, fmt.Sprintf(expr, len(args)))
	}
	if p.Name != nil {
		add("name = $%d", *p.Name)
	}
	if p.ClearCode {
		set = append(set, "code = NULL")
	} else if p.Code != nil {
		add("code = $%d", *p.Code)
	}
	if p.ClearProfessor {
		set = append(set, "professor = NULL")
	} else if p.Professor != nil {
		add("professor = $%d", *p.Professor)
	}
	if p.ClearRoom {
		set = append(set, "room = NULL")
	} else if p.Room != nil {
		add("room = $%d", *p.Room)
	}
	if p.ClearSemester {
		set = append(set, "semester = NULL")
	} else if p.Semester != nil {
		add("semester = $%d", *p.Semester)
	}
	if p.ClearCredits {
		set = append(set, "credits = NULL")
	} else if p.Credits != nil {
		add("credits = $%d", *p.Credits)
	}
	if p.ClearTotalClasses {
		set = append(set, "total_classes = NULL")
	} else if p.TotalClasses != nil {
		add("total_classes = $%d", *p.TotalClasses)
	}
	if p.ClearAttendance {
		set = append(set, "min_attendance_pct = NULL")
	} else if p.MinAttendancePct != nil {
		add("min_attendance_pct = $%d", *p.MinAttendancePct)
	}
	if p.AverageDecimalPlaces != nil {
		add("average_decimal_places = $%d", *p.AverageDecimalPlaces)
	}
	if p.Status != nil {
		add("status = $%d", *p.Status)
	}
	if len(set) == 0 {
		return nil, fmt.Errorf("no fields to update")
	}
	query := fmt.Sprintf(`
		UPDATE academic.subjects s
		SET %s
		WHERE s.id = $1 AND EXISTS (
			SELECT 1 FROM academic.curricula c
			WHERE c.id = s.curriculum_id AND c.user_id = $2
		)
		RETURNING s.`+strings.ReplaceAll(subjectColumns, ", ", ", s."), strings.Join(set, ", "))
	s, err := scanSubject(r.pool.QueryRow(ctx, query, args...))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, nil
		}
		return nil, fmt.Errorf("update subject: %w", err)
	}
	return s, nil
}

// Delete borra una materia propia (schedules caen por CASCADE).
// False si no existe o su malla es ajena.
func (r *SubjectRepository) Delete(ctx context.Context, id, userID string) (bool, error) {
	tag, err := r.pool.Exec(ctx, `
		DELETE FROM academic.subjects s
		WHERE s.id = $1 AND EXISTS (
			SELECT 1 FROM academic.curricula c
			WHERE c.id = s.curriculum_id AND c.user_id = $2
		)
	`, id, userID)
	if err != nil {
		return false, fmt.Errorf("delete subject: %w", err)
	}
	return tag.RowsAffected() > 0, nil
}
