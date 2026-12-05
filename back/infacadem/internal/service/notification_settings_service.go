package service

import (
	"context"

	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

// NotificationSettingsStore es el contrato que el service espera del
// repository (en tests se usa un falso en memoria).
type NotificationSettingsStore interface {
	Get(ctx context.Context, userID string) (model.NotificationSettings, error)
	SetEvaluationEmailReminders(ctx context.Context, userID string, enabled bool) (model.NotificationSettings, error)
}

// NotificationSettingsPatch: campos opcionales de PATCH (nil = sin cambio).
type NotificationSettingsPatch struct {
	EvaluationEmailReminders *bool
}

// NotificationSettingsService gestiona las preferencias de notificación
// académicas del propio usuario (5_4_4). El user_id siempre sale del token.
type NotificationSettingsService struct {
	repo NotificationSettingsStore
}

func NewNotificationSettingsService(repo NotificationSettingsStore) *NotificationSettingsService {
	return &NotificationSettingsService{repo: repo}
}

// Get devuelve las preferencias (por defecto, recordatorios activados).
func (s *NotificationSettingsService) Get(ctx context.Context, userID string) (model.NotificationSettings, error) {
	uid, err := ValidateUUID(userID)
	if err != nil {
		return model.NotificationSettings{}, err
	}
	return s.repo.Get(ctx, uid)
}

// Update aplica el patch. Sin campos responde los valores actuales sin
// escribir (el handler ya rechaza un body vacío con 400).
func (s *NotificationSettingsService) Update(ctx context.Context, userID string, p NotificationSettingsPatch) (model.NotificationSettings, error) {
	uid, err := ValidateUUID(userID)
	if err != nil {
		return model.NotificationSettings{}, err
	}
	if p.EvaluationEmailReminders == nil {
		return s.repo.Get(ctx, uid)
	}
	return s.repo.SetEvaluationEmailReminders(ctx, uid, *p.EvaluationEmailReminders)
}
