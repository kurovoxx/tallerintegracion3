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
// recordatorios de evaluaciones (migraciones 007 y 008, 5_4_4).
type EvaluationReminderRepository struct {
	pool *pgxpool.Pool
}

func NewEvaluationReminderRepository(pool *pgxpool.Pool) *EvaluationReminderRepository {
	return &EvaluationReminderRepository{pool: pool}
}

// PlanRun ejecuta, una sola vez, la corrida `slot` del día sendDate
// (yyyy-MM-dd, hora de Chile). tomorrow es sendDate + 1 y dayAfter es
// sendDate + 2 (fechas civiles, ver civil_date.go).
//
//   - main: evaluaciones de hoy (kind today), mañana (tomorrow) y pasado
//     mañana (day_after).
//   - extra: evaluaciones de mañana y pasado mañana (las de hoy agregadas
//     después de la main no se avisan a las 20:00).
//
// En ambos casos: pendientes, sin nota, de usuarios con la preferencia
// activa, sin un ítem activo de ESE MISMO DÍA DE ENVÍO para esa evaluación
// y fecha (deduplicación diaria, migración 009: si salió a las 09:00 no se
// repite a las 20:00, pero al día siguiente puede volver a aparecer) y sin
// otra entrega vigente del usuario en la misma corrida. Una entrega por
// usuario, con next_attempt_at = now para enviarla en la misma pasada.
//
// La corrida queda registrada en evaluation_reminder_runs en la misma
// transacción y bajo pg_advisory_xact_lock: entre réplicas, solo una la
// ejecuta. Si ya estaba registrada devuelve Created=false sin planificar.
func (r *EvaluationReminderRepository) PlanRun(ctx context.Context, sendDate, tomorrow, dayAfter, slot string, now time.Time) (model.ReminderPlan, error) {
	var plan model.ReminderPlan
	tx, err := r.pool.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return plan, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, planLockKey); err != nil {
		return plan, fmt.Errorf("plan lock: %w", err)
	}
	var done bool
	if err := tx.QueryRow(ctx, `
		SELECT EXISTS (
			SELECT 1 FROM academic.evaluation_reminder_runs
			WHERE send_date = $1::date AND slot = $2::varchar
		)`, sendDate, slot).Scan(&done); err != nil {
		return plan, fmt.Errorf("plan run check: %w", err)
	}
	if done {
		return plan, nil
	}
	tag, err := tx.Exec(ctx, `
		WITH candidates AS (
			SELECT c.user_id, g.id AS grade_id, g.scheduled_date,
			       CASE WHEN g.scheduled_date = $1::date THEN 'today'
			            WHEN g.scheduled_date = $2::date THEN 'tomorrow'
			            ELSE 'day_after' END AS kind
			FROM academic.grades g
			JOIN academic.subjects s ON s.id = g.subject_id
			JOIN academic.curricula c ON c.id = s.curriculum_id
			LEFT JOIN academic.notification_settings ns ON ns.user_id = c.user_id
			WHERE (g.scheduled_date IN ($2::date, $3::date)
			       OR ($4::varchar = 'main' AND g.scheduled_date = $1::date))
			  AND g.status = 'pending'
			  AND g.score IS NULL
			  AND COALESCE(ns.evaluation_email_reminders, true)
			  AND NOT EXISTS (
				SELECT 1 FROM academic.evaluation_reminder_items i
				WHERE i.grade_id = g.id AND i.scheduled_date = g.scheduled_date
				  AND i.send_date = $1::date AND i.active
			  )
			  AND NOT EXISTS (
				SELECT 1 FROM academic.evaluation_reminder_deliveries d
				WHERE d.user_id = c.user_id AND d.send_date = $1::date AND d.slot = $4::varchar
				  AND d.status IN ('pending', 'processing', 'sent')
			  )
		), deliveries AS (
			INSERT INTO academic.evaluation_reminder_deliveries (user_id, send_date, slot, next_attempt_at)
			SELECT DISTINCT user_id, $1::date, $4::varchar, $5::timestamptz FROM candidates
			ON CONFLICT DO NOTHING
			RETURNING id, user_id
		)
		INSERT INTO academic.evaluation_reminder_items (delivery_id, grade_id, scheduled_date, kind, send_date)
		SELECT d.id, c.grade_id, c.scheduled_date, c.kind, $1::date
		FROM candidates c
		JOIN deliveries d ON d.user_id = c.user_id
		ON CONFLICT DO NOTHING`, sendDate, tomorrow, dayAfter, slot, now.UTC())
	if err != nil {
		return plan, fmt.Errorf("plan run: %w", err)
	}
	plan.Planned = tag.RowsAffected()
	if _, err := tx.Exec(ctx, `
		INSERT INTO academic.evaluation_reminder_runs (send_date, slot, ran_at, planned)
		VALUES ($1::date, $2::varchar, $3::timestamptz, $4::int)`,
		sendDate, slot, now.UTC(), plan.Planned); err != nil {
		return plan, fmt.Errorf("plan run mark: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return plan, err
	}
	plan.Created = true
	return plan, nil
}

// CloseStale cierra como skipped/window_closed las entregas de días
// anteriores a today que siguen pendientes (o en curso con el lease vencido)
// y libera sus ítems, para que esas evaluaciones puedan entrar en la
// siguiente corrida. Devuelve cuántas entregas cerró.
func (r *EvaluationReminderRepository) CloseStale(ctx context.Context, today string, now time.Time) (int64, error) {
	tx, err := r.pool.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return 0, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	rows, err := tx.Query(ctx, `
		UPDATE academic.evaluation_reminder_deliveries
		SET status = 'skipped', reason = 'window_closed', locked_until = NULL, updated_at = now()
		WHERE send_date < $1::date
		  AND (status = 'pending' OR (status = 'processing' AND locked_until <= $2::timestamptz))
		RETURNING id`, today, now.UTC())
	if err != nil {
		return 0, fmt.Errorf("close stale: %w", err)
	}
	var ids []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return 0, err
		}
		ids = append(ids, id)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return 0, err
	}
	if len(ids) > 0 {
		if _, err := tx.Exec(ctx, `
			UPDATE academic.evaluation_reminder_items SET active = false
			WHERE delivery_id = ANY($1::uuid[]) AND active`, ids); err != nil {
			return 0, fmt.Errorf("close stale items: %w", err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return 0, err
	}
	return int64(len(ids)), nil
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
		RETURNING d.id, d.user_id, to_char(d.send_date, 'YYYY-MM-DD'), COALESCE(d.slot, ''), d.attempts`,
		now.UTC(), now.Add(lease).UTC()).Scan(&d.ID, &d.UserID, &d.SendDate, &d.Slot, &d.Attempts)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("claim reminder: %w", err)
	}
	return &d, nil
}

// ListValidItems revalida los ítems activos de una delivery justo antes de
// enviar: solo devuelve evaluaciones que siguen existiendo, del mismo
// usuario, con la misma fecha planificada, pendientes y sin nota.
func (r *EvaluationReminderRepository) ListValidItems(ctx context.Context, deliveryID string) ([]model.ReminderItem, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT g.id, g.name, s.name, p.name, g.is_final_exam, g.weight::float8,
		       to_char(i.scheduled_date, 'YYYY-MM-DD'), i.kind
		FROM academic.evaluation_reminder_items i
		JOIN academic.evaluation_reminder_deliveries d ON d.id = i.delivery_id
		JOIN academic.grades g ON g.id = i.grade_id
		JOIN academic.subjects s ON s.id = g.subject_id
		JOIN academic.curricula c ON c.id = s.curriculum_id AND c.user_id = d.user_id
		LEFT JOIN academic.grades p ON p.id = g.parent_grade_id
		WHERE i.delivery_id = $1::uuid
		  AND i.active
		  AND g.scheduled_date = i.scheduled_date
		  AND g.status = 'pending'
		  AND g.score IS NULL
		ORDER BY i.scheduled_date, s.name, p.name NULLS FIRST, g.name`, deliveryID)
	if err != nil {
		return nil, fmt.Errorf("list reminder items: %w", err)
	}
	defer rows.Close()
	var out []model.ReminderItem
	for rows.Next() {
		var it model.ReminderItem
		if err := rows.Scan(&it.GradeID, &it.Name, &it.SubjectName, &it.ParentName, &it.IsFinalExam, &it.Weight, &it.ScheduledDate, &it.Kind); err != nil {
			return nil, fmt.Errorf("scan reminder item: %w", err)
		}
		out = append(out, it)
	}
	return out, rows.Err()
}

// Finish cierra una delivery tomada (fencing por attempts): solo actualiza
// si sigue en processing con el mismo attempts con que se tomó. false =
// otro worker la retomó tras vencer el lease; el llamador no debe insistir.
//
// En la misma transacción ajusta sus ítems:
//   - sent: quedan activos solo los notificados (NotifiedGradeIDs); los que
//     se descartaron al revalidar se liberan.
//   - skipped/failed: se liberan todos, para que otra corrida los considere
//     (p. ej. tras reactivar la preferencia o verificar el correo).
//   - pending (reintento): siguen reservados.
func (r *EvaluationReminderRepository) Finish(ctx context.Context, d model.ReminderDelivery, out model.ReminderOutcome) (bool, error) {
	var next any
	if out.NextAttemptAt != nil {
		next = out.NextAttemptAt.UTC()
	}
	tx, err := r.pool.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return false, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	tag, err := tx.Exec(ctx, `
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
	if tag.RowsAffected() != 1 {
		return false, nil
	}
	switch out.Status {
	case model.ReminderSent:
		notified := out.NotifiedGradeIDs
		if notified == nil {
			notified = []string{}
		}
		_, err = tx.Exec(ctx, `
			UPDATE academic.evaluation_reminder_items SET active = false
			WHERE delivery_id = $1::uuid AND active AND NOT (grade_id = ANY($2::uuid[]))`, d.ID, notified)
	case model.ReminderSkipped, model.ReminderFailed:
		_, err = tx.Exec(ctx, `
			UPDATE academic.evaluation_reminder_items SET active = false
			WHERE delivery_id = $1::uuid AND active`, d.ID)
	}
	if err != nil {
		return false, fmt.Errorf("finish reminder items: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return false, err
	}
	return true, nil
}
