package repository

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

// planLockKey serializa la planificación entre réplicas (HPA de infacadem
// llega a 2): pg_advisory_xact_lock se libera solo al cerrar la transacción.
const planLockKey = "academic.evaluation_reminders.plan"

// EvaluationReminderRepository persiste el ciclo de vida de los
// recordatorios de evaluaciones (migración 006, 5_4_4).
type EvaluationReminderRepository struct {
	pool *pgxpool.Pool
}

func NewEvaluationReminderRepository(pool *pgxpool.Pool) *EvaluationReminderRepository {
	return &EvaluationReminderRepository{pool: pool}
}

// PlanDay crea, para cada usuario con evaluaciones pendientes en
// evaluationDate (yyyy-MM-dd) aún no recordadas y con la preferencia activa,
// una delivery pending con sus ítems. Idempotente: una evaluación ya
// incluida para esa fecha no vuelve a planificarse. next_attempt_at = now
// (el mismo instante con que la pasada busca deliveries), así lo
// planificado se envía en esa misma pasada. Devuelve cuántas evaluaciones
// quedaron planificadas.
func (r *EvaluationReminderRepository) PlanDay(ctx context.Context, evaluationDate string, now time.Time) (int64, error) {
	tx, err := r.pool.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return 0, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, planLockKey); err != nil {
		return 0, fmt.Errorf("plan lock: %w", err)
	}
	tag, err := tx.Exec(ctx, `
		WITH candidates AS (
			SELECT c.user_id, g.id AS grade_id, g.scheduled_date
			FROM academic.grades g
			JOIN academic.subjects s ON s.id = g.subject_id
			JOIN academic.curricula c ON c.id = s.curriculum_id
			LEFT JOIN academic.notification_settings ns ON ns.user_id = c.user_id
			WHERE g.scheduled_date = $1::date
			  AND g.status = 'pending'
			  AND g.score IS NULL
			  AND COALESCE(ns.evaluation_email_reminders, true)
			  AND NOT EXISTS (
				SELECT 1 FROM academic.evaluation_reminder_items i
				WHERE i.grade_id = g.id AND i.scheduled_date = g.scheduled_date
			  )
		), deliveries AS (
			INSERT INTO academic.evaluation_reminder_deliveries (user_id, evaluation_date, next_attempt_at)
			SELECT DISTINCT user_id, $1::date, $2::timestamptz FROM candidates
			RETURNING id, user_id
		)
		INSERT INTO academic.evaluation_reminder_items (delivery_id, grade_id, scheduled_date)
		SELECT d.id, c.grade_id, c.scheduled_date
		FROM candidates c
		JOIN deliveries d ON d.user_id = c.user_id
		ON CONFLICT DO NOTHING`, evaluationDate, now.UTC())
	if err != nil {
		return 0, fmt.Errorf("plan day: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return 0, err
	}
	return tag.RowsAffected(), nil
}

// ClaimNext toma la delivery abierta más antigua: pending con
// next_attempt_at vencido, o processing con lease vencido (proceso caído).
// La pasa a processing con lease hasta now+lease e incrementa attempts.
// SKIP LOCKED evita que dos réplicas tomen la misma. nil si no hay ninguna.
func (r *EvaluationReminderRepository) ClaimNext(ctx context.Context, now time.Time, lease time.Duration) (*model.ReminderDelivery, error) {
	var d model.ReminderDelivery
	err := r.pool.QueryRow(ctx, `
		UPDATE academic.evaluation_reminder_deliveries d
		SET status = 'processing',
		    attempts = d.attempts + 1,
		    locked_until = $2::timestamptz,
		    updated_at = now()
		WHERE d.id = (
			SELECT id FROM academic.evaluation_reminder_deliveries
			WHERE (status = 'pending' AND next_attempt_at <= $1::timestamptz)
			   OR (status = 'processing' AND locked_until <= $1::timestamptz)
			ORDER BY next_attempt_at, created_at
			LIMIT 1
			FOR UPDATE SKIP LOCKED
		)
		RETURNING d.id, d.user_id, to_char(d.evaluation_date, 'YYYY-MM-DD'), d.attempts`,
		now.UTC(), now.Add(lease).UTC()).Scan(&d.ID, &d.UserID, &d.EvaluationDate, &d.Attempts)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("claim reminder: %w", err)
	}
	return &d, nil
}

// ListValidItems revalida los ítems de una delivery justo antes de enviar:
// solo devuelve evaluaciones que siguen existiendo, del mismo usuario, con
// la misma fecha planificada, pendientes y sin nota.
func (r *EvaluationReminderRepository) ListValidItems(ctx context.Context, deliveryID string) ([]model.ReminderItem, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT g.id, g.name, s.name, p.name, g.is_final_exam, g.weight::float8
		FROM academic.evaluation_reminder_items i
		JOIN academic.evaluation_reminder_deliveries d ON d.id = i.delivery_id
		JOIN academic.grades g ON g.id = i.grade_id
		JOIN academic.subjects s ON s.id = g.subject_id
		JOIN academic.curricula c ON c.id = s.curriculum_id AND c.user_id = d.user_id
		LEFT JOIN academic.grades p ON p.id = g.parent_grade_id
		WHERE i.delivery_id = $1
		  AND g.scheduled_date = i.scheduled_date
		  AND g.status = 'pending'
		  AND g.score IS NULL
		ORDER BY s.name, p.name NULLS FIRST, g.name`, deliveryID)
	if err != nil {
		return nil, fmt.Errorf("list reminder items: %w", err)
	}
	defer rows.Close()
	var out []model.ReminderItem
	for rows.Next() {
		var it model.ReminderItem
		if err := rows.Scan(&it.GradeID, &it.Name, &it.SubjectName, &it.ParentName, &it.IsFinalExam, &it.Weight); err != nil {
			return nil, fmt.Errorf("scan reminder item: %w", err)
		}
		out = append(out, it)
	}
	return out, rows.Err()
}

// Finish cierra una delivery tomada (fencing por attempts): solo actualiza
// si sigue en processing con el mismo attempts con que se tomó. false =
// otro worker la retomó tras vencer el lease; el llamador no debe insistir.
func (r *EvaluationReminderRepository) Finish(ctx context.Context, d model.ReminderDelivery, out model.ReminderOutcome) (bool, error) {
	var next any
	if out.NextAttemptAt != nil {
		next = out.NextAttemptAt.UTC()
	}
	tag, err := r.pool.Exec(ctx, `
		UPDATE academic.evaluation_reminder_deliveries
		SET status = $3::varchar,
		    reason = NULLIF($4::varchar, ''),
		    last_error = NULLIF($5::text, ''),
		    locked_until = NULL,
		    sent_at = CASE WHEN $3::varchar = 'sent' THEN now() ELSE sent_at END,
		    next_attempt_at = COALESCE($6::timestamptz, next_attempt_at),
		    updated_at = now()
		WHERE id = $1::uuid AND status = 'processing' AND attempts = $2::int`,
		d.ID, d.Attempts, out.Status, out.Reason, out.Err, next)
	if err != nil {
		return false, fmt.Errorf("finish reminder: %w", err)
	}
	return tag.RowsAffected() == 1, nil
}
