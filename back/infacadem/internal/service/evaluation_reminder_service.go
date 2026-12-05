package service

import (
	"context"
	"errors"
	"log"
	"time"
	_ "time/tzdata" // America/Santiago aunque la imagen no traiga zoneinfo

	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/identity"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/mail"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

// EvaluationReminderStore es lo que el worker necesita de la BD.
type EvaluationReminderStore interface {
	PlanDay(ctx context.Context, evaluationDate string, now time.Time) (int64, error)
	ClaimNext(ctx context.Context, now time.Time, lease time.Duration) (*model.ReminderDelivery, error)
	ListValidItems(ctx context.Context, deliveryID string) ([]model.ReminderItem, error)
	Finish(ctx context.Context, d model.ReminderDelivery, out model.ReminderOutcome) (bool, error)
}

// ReminderRecipients resuelve correo y verificación en Auth (fail-closed).
type ReminderRecipients interface {
	LookupRecipients(ctx context.Context, userIDs []string) (map[string]identity.Recipient, error)
}

// ReminderMailer envía el correo (*mail.SMTPMailer en producción).
type ReminderMailer interface {
	Send(ctx context.Context, msg mail.Message) error
	FromDomain() string
}

// EvaluationReminderConfig parametriza el worker. Ceros = valores por
// defecto (ver withDefaults).
type EvaluationReminderConfig struct {
	Location    *time.Location // zona de "día anterior" y hora de envío
	SendHour    int            // desde esta hora local se planifica (main usa 9)
	Lease       time.Duration  // tiempo máximo en processing (5 min)
	MaxAttempts int            // intentos antes de failed (5)
	BaseBackoff time.Duration  // espera del 1er reintento, luego x2 (5 min)
	MaxBackoff  time.Duration  // tope de espera entre reintentos (1 h)
	BatchSize   int            // deliveries por pasada (50)
}

func (c EvaluationReminderConfig) withDefaults() EvaluationReminderConfig {
	if c.Location == nil {
		c.Location = SantiagoLocation()
	}
	if c.SendHour < 0 || c.SendHour > 23 {
		c.SendHour = 9
	}
	if c.Lease <= 0 {
		c.Lease = 5 * time.Minute
	}
	if c.MaxAttempts <= 0 {
		c.MaxAttempts = 5
	}
	if c.BaseBackoff <= 0 {
		c.BaseBackoff = 5 * time.Minute
	}
	if c.MaxBackoff <= 0 {
		c.MaxBackoff = time.Hour
	}
	if c.BatchSize <= 0 {
		c.BatchSize = 50
	}
	return c
}

// SantiagoLocation devuelve America/Santiago (tzdata embebido; si aun así
// fallara, UTC-3 fijo como en social/meeting_mail_notifier.go).
func SantiagoLocation() *time.Location {
	loc, err := time.LoadLocation("America/Santiago")
	if err != nil {
		return time.FixedZone("CLT", -3*3600)
	}
	return loc
}

// EvaluationReminderService envía, el día anterior y desde las 09:00 de
// Chile, un correo resumen por usuario con sus evaluaciones pendientes del
// día siguiente (5_4_4). Todo el estado vive en Postgres, así que varias
// réplicas pueden correr el worker a la vez (lock de planificación, SKIP
// LOCKED, lease y fencing por attempts).
type EvaluationReminderService struct {
	store      EvaluationReminderStore
	settings   NotificationSettingsStore
	recipients ReminderRecipients
	mailer     ReminderMailer
	cfg        EvaluationReminderConfig
}

func NewEvaluationReminderService(store EvaluationReminderStore, settings NotificationSettingsStore, recipients ReminderRecipients, mailer ReminderMailer, cfg EvaluationReminderConfig) *EvaluationReminderService {
	return &EvaluationReminderService{store: store, settings: settings, recipients: recipients, mailer: mailer, cfg: cfg.withDefaults()}
}

// RunStats resume una pasada (para logs y tests).
type RunStats struct {
	Planned int64
	Sent    int
	Skipped int
	Retried int
	Failed  int
	Lost    int // la delivery fue retomada por otro worker (lease vencido)
}

func (s RunStats) empty() bool {
	return s == RunStats{}
}

// RunOnce ejecuta una pasada: planifica (si ya pasó la hora de envío) y
// procesa hasta BatchSize deliveries abiertas, de a una para que cada lease
// cubra un único envío.
func (s *EvaluationReminderService) RunOnce(ctx context.Context, now time.Time) (RunStats, error) {
	var stats RunStats
	local := now.In(s.cfg.Location)
	// Fechas civiles en hora de Chile (ver civil_date.go: sin medianoches
	// locales, que no existen en el cambio de horario de septiembre).
	today := civilDateIn(now, s.cfg.Location)
	if local.Hour() >= s.cfg.SendHour {
		tomorrow, err := addCivilDays(today, 1)
		if err != nil {
			return stats, err
		}
		planned, err := s.store.PlanDay(ctx, tomorrow, now)
		if err != nil {
			return stats, err
		}
		stats.Planned = planned
	}
	for i := 0; i < s.cfg.BatchSize; i++ {
		if err := ctx.Err(); err != nil {
			return stats, err
		}
		d, err := s.store.ClaimNext(ctx, now, s.cfg.Lease)
		if err != nil {
			return stats, err
		}
		if d == nil {
			break
		}
		outcome := s.process(ctx, *d, today, now)
		// El cierre no depende del contexto de la pasada: si este vence justo
		// tras un envío aceptado, igual hay que registrar `sent` para no
		// reenviar al vencer el lease.
		finishCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
		ok, err := s.store.Finish(finishCtx, *d, outcome)
		cancel()
		if err != nil {
			// Queda en processing: otra pasada la retoma al vencer el lease.
			log.Printf("evaluation reminders: cerrar delivery=%s: %v", d.ID, err)
			continue
		}
		if !ok {
			stats.Lost++
			continue
		}
		switch outcome.Status {
		case model.ReminderSent:
			stats.Sent++
		case model.ReminderSkipped:
			stats.Skipped++
		case model.ReminderFailed:
			stats.Failed++
		case model.ReminderPending:
			stats.Retried++
		}
	}
	return stats, nil
}

// process decide el destino de una delivery tomada. Nunca devuelve error:
// todo fallo se traduce en reintento o en un estado final con motivo.
func (s *EvaluationReminderService) process(ctx context.Context, d model.ReminderDelivery, today string, now time.Time) model.ReminderOutcome {
	if d.Attempts > s.cfg.MaxAttempts {
		return model.ReminderOutcome{Status: model.ReminderFailed, Reason: model.ReminderReasonMaxAttempts}
	}
	// Nunca se envía el día de la evaluación ni después.
	if d.EvaluationDate <= today {
		return model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonExpired}
	}
	prefs, err := s.settings.Get(ctx, d.UserID)
	if err != nil {
		return s.retry(d, now, "settings: "+err.Error())
	}
	if !prefs.EvaluationEmailReminders {
		return model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonDisabled}
	}
	items, err := s.store.ListValidItems(ctx, d.ID)
	if err != nil {
		return s.retry(d, now, err.Error())
	}
	if len(items) == 0 {
		return model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonNoEvaluations}
	}
	found, err := s.recipients.LookupRecipients(ctx, []string{d.UserID})
	if err != nil {
		return s.retry(d, now, err.Error())
	}
	r, ok := found[d.UserID]
	switch {
	case !ok:
		return model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonUserNotFound}
	case !r.EmailVerified:
		return model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonUnverified}
	case r.Email == "":
		return model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonNoEmail}
	}
	email := BuildReminderEmail(d.EvaluationDate, items)
	err = s.mailer.Send(ctx, mail.Message{
		To:        r.Email,
		Subject:   email.Subject,
		Text:      email.Text,
		HTML:      email.HTML,
		MessageID: "evaluation-reminder-" + d.ID + "@" + s.mailer.FromDomain(),
	})
	if err != nil {
		var se *mail.SMTPError
		if errors.As(err, &se) && se.Permanent() {
			return model.ReminderOutcome{Status: model.ReminderFailed, Reason: model.ReminderReasonRejected, Err: err.Error()}
		}
		return s.retry(d, now, err.Error())
	}
	return model.ReminderOutcome{Status: model.ReminderSent}
}

// retry vuelve la delivery a pending con backoff exponencial, o la marca
// failed si ya agotó los intentos.
func (s *EvaluationReminderService) retry(d model.ReminderDelivery, now time.Time, cause string) model.ReminderOutcome {
	if d.Attempts >= s.cfg.MaxAttempts {
		return model.ReminderOutcome{Status: model.ReminderFailed, Reason: model.ReminderReasonMaxAttempts, Err: cause}
	}
	wait := s.cfg.BaseBackoff
	for i := 1; i < d.Attempts && wait < s.cfg.MaxBackoff; i++ {
		wait *= 2
	}
	wait = min(wait, s.cfg.MaxBackoff)
	next := now.Add(wait)
	return model.ReminderOutcome{Status: model.ReminderPending, Reason: model.ReminderReasonRetry, Err: cause, NextAttemptAt: &next}
}

// RunWorker corre una pasada al arrancar y luego cada interval hasta que
// ctx se cancele. Solo registra en logs las pasadas con actividad.
func (s *EvaluationReminderService) RunWorker(ctx context.Context, interval time.Duration) {
	if interval <= 0 {
		interval = 5 * time.Minute
	}
	run := func() {
		passCtx, cancel := context.WithTimeout(ctx, 2*time.Minute)
		defer cancel()
		stats, err := s.RunOnce(passCtx, time.Now())
		if err != nil && ctx.Err() == nil {
			log.Printf("evaluation reminders: pasada con error: %v", err)
		}
		if !stats.empty() {
			log.Printf("evaluation reminders: planned=%d sent=%d skipped=%d retried=%d failed=%d lost=%d",
				stats.Planned, stats.Sent, stats.Skipped, stats.Retried, stats.Failed, stats.Lost)
		}
	}
	run()
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			run()
		}
	}
}
