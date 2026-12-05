package repository

import (
	"context"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

// NotificationSettingsRepository persiste academic.notification_settings
// (5_4_4). Una fila por usuario; su ausencia equivale a los valores por
// defecto, así que solo se escribe cuando el usuario cambia algo.
type NotificationSettingsRepository struct {
	pool *pgxpool.Pool
}

func NewNotificationSettingsRepository(pool *pgxpool.Pool) *NotificationSettingsRepository {
	return &NotificationSettingsRepository{pool: pool}
}

// Get devuelve las preferencias del usuario o los valores por defecto si
// todavía no tiene fila.
func (r *NotificationSettingsRepository) Get(ctx context.Context, userID string) (model.NotificationSettings, error) {
	out := model.DefaultNotificationSettings()
	err := r.pool.QueryRow(ctx, `
		SELECT evaluation_email_reminders
		FROM academic.notification_settings
		WHERE user_id = $1`, userID).Scan(&out.EvaluationEmailReminders)
	if errors.Is(err, pgx.ErrNoRows) {
		return model.DefaultNotificationSettings(), nil
	}
	if err != nil {
		return model.NotificationSettings{}, err
	}
	return out, nil
}

// SetEvaluationEmailReminders crea o actualiza la preferencia (upsert) y
// devuelve el estado resultante.
func (r *NotificationSettingsRepository) SetEvaluationEmailReminders(ctx context.Context, userID string, enabled bool) (model.NotificationSettings, error) {
	var out model.NotificationSettings
	err := r.pool.QueryRow(ctx, `
		INSERT INTO academic.notification_settings (user_id, evaluation_email_reminders, updated_at)
		VALUES ($1, $2, now())
		ON CONFLICT (user_id) DO UPDATE
		SET evaluation_email_reminders = EXCLUDED.evaluation_email_reminders,
		    updated_at = now()
		RETURNING evaluation_email_reminders`, userID, enabled).Scan(&out.EvaluationEmailReminders)
	if err != nil {
		return model.NotificationSettings{}, err
	}
	return out, nil
}
