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
	PlanRun(ctx context.Context, sendDate, tomorrow, dayAfter, slot string, now time.Time) (model.ReminderPlan, error)
	CloseStale(ctx context.Context, today string, now time.Time) (int64, error)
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

// Horario por defecto (hora local de Location): resumen principal desde las
// 09:00, resumen adicional desde las 20:00 y nada a partir de las 22:00.
const (
	DefaultReminderSendHour   = 9
	DefaultReminderSecondHour = 20
	DefaultReminderCutoffHour = 22
)

// EvaluationReminderConfig parametriza el worker. Ceros = valores por
// defecto (ver withDefaults).
type EvaluationReminderConfig struct {
	Location    *time.Location // zona de las fechas civiles y del horario (America/Santiago)
	SendHour    int            // corrida main desde esta hora local (9)
	SecondHour  int            // corrida extra desde esta hora local (20)
	CutoffHour  int            // nada se envía desde esta hora local (22)
	Lease       time.Duration  // tiempo máximo en processing (5 min)
	MaxAttempts int            // intentos antes de failed (5)
	BaseBackoff time.Duration  // espera del 1er reintento, luego x2 (5 min)
	MaxBackoff  time.Duration  // tope de espera entre reintentos (1 h)
	BatchSize   int            // deliveries por pasada (50)
	// Now es el reloj del worker (time.Now). Inyectable en tests.
	Now func() time.Time
}

// ValidReminderHours dice si el horario es coherente: 0 < main < extra <
// corte <= 24. Lo usa withDefaults y la configuración del servicio.
func ValidReminderHours(send, second, cutoff int) bool {
	return send > 0 && send < second && second < cutoff && cutoff <= 24
}

func (c EvaluationReminderConfig) withDefaults() EvaluationReminderConfig {
	if c.Location == nil {
		c.Location = SantiagoLocation()
	}
	if c.SendHour == 0 && c.SecondHour == 0 && c.CutoffHour == 0 {
		c.SendHour, c.SecondHour, c.CutoffHour = DefaultReminderSendHour, DefaultReminderSecondHour, DefaultReminderCutoffHour
	}
	if !ValidReminderHours(c.SendHour, c.SecondHour, c.CutoffHour) {
		log.Printf("evaluation reminders: horario inválido %d/%d/%d, uso %d/%d/%d",
			c.SendHour, c.SecondHour, c.CutoffHour,
			DefaultReminderSendHour, DefaultReminderSecondHour, DefaultReminderCutoffHour)
		c.SendHour, c.SecondHour, c.CutoffHour = DefaultReminderSendHour, DefaultReminderSecondHour, DefaultReminderCutoffHour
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
	if c.Now == nil {
		c.Now = time.Now
	}
	return c
}

// deliveryTimeout acota el trabajo de una entrega (Auth + SMTP). Es la
// mitad del lease. Invariante de seguridad entre réplicas: el lease se
// cuenta desde la hora real del claim y una entrega tomada termina en a lo
// más deliveryTimeout + finishTimeout (con el lease mínimo de 1m: 30s + 10s
// < 60s), así que ninguna otra réplica puede retomarla mientras sigue en
// curso. Por eso no hace falta renovar el lease.
func (c EvaluationReminderConfig) deliveryTimeout() time.Duration {
	return c.Lease / 2
}

// finishTimeout acota el cierre (Finish) de una entrega.
const finishTimeout = 10 * time.Second

// passClock devuelve la hora actual de la pasada: el `now` con que empezó
// más el tiempo real transcurrido según cfg.Now. En producción es la hora
// real; en tests permite simular el paso del tiempo con un reloj falso.
func (s *EvaluationReminderService) passClock(now time.Time) func() time.Time {
	started := s.cfg.Now()
	return func() time.Time { return now.Add(s.cfg.Now().Sub(started)) }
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

// EvaluationReminderService envía por correo resúmenes de las evaluaciones
// pendientes (5_4_4), con como máximo dos correos por usuario y día:
//
//   - main: primera pasada desde las 09:00 de Chile. Evaluaciones de hoy,
//     mañana y pasado mañana (ventana de tres días).
//   - extra: primera pasada desde las 20:00. Evaluaciones de mañana y
//     pasado mañana que no salieron en el resumen de la mañana (agregadas
//     o liberadas después de él).
//   - Desde las 22:00 no se planifica ni se envía nada.
//
// Deduplicación diaria: una evaluación aparece como máximo una vez por día
// de envío (ítems activos por grade_id + scheduled_date + send_date). Al día
// siguiente puede volver a aparecer, así que una evaluación se recuerda
// hasta tres días seguidos (pasado mañana, mañana y hoy).
//
// Todo el estado vive en Postgres, así que varias réplicas pueden correr el
// worker a la vez (corridas registradas bajo lock, SKIP LOCKED, lease y
// fencing por attempts).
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
	Closed  int64 // entregas de días anteriores cerradas (window_closed)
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

// inWindow: la hora local está dentro de [SendHour, CutoffHour).
func (s *EvaluationReminderService) inWindow(local time.Time) bool {
	return local.Hour() >= s.cfg.SendHour && local.Hour() < s.cfg.CutoffHour
}

// RunOnce ejecuta una pasada:
//  1. cierra entregas de días anteriores que quedaron abiertas,
//  2. fuera de la ventana [SendHour, CutoffHour) no hace nada más,
//  3. ejecuta la corrida main del día (si no se hizo) y, desde SecondHour y
//     en una pasada posterior a la main, la corrida extra (si no se hizo),
//  4. procesa hasta BatchSize entregas abiertas, de a una.
func (s *EvaluationReminderService) RunOnce(ctx context.Context, now time.Time) (RunStats, error) {
	var stats RunStats
	current := s.passClock(now)
	local := now.In(s.cfg.Location)
	// Fechas civiles en hora de Chile (ver civil_date.go: sin medianoches
	// locales, que no existen en el cambio de horario de septiembre).
	today := civilDateIn(now, s.cfg.Location)
	closed, err := s.store.CloseStale(ctx, today, now)
	if err != nil {
		return stats, err
	}
	stats.Closed = closed
	if !s.inWindow(local) {
		return stats, nil
	}
	tomorrow, err := addCivilDays(today, 1)
	if err != nil {
		return stats, err
	}
	dayAfter, err := addCivilDays(today, 2)
	if err != nil {
		return stats, err
	}
	mainRun, err := s.store.PlanRun(ctx, today, tomorrow, dayAfter, model.ReminderSlotMain, now)
	if err != nil {
		return stats, err
	}
	stats.Planned += mainRun.Planned
	// La extra nunca en la misma pasada que la main: si el servicio vuelve
	// tarde (p. ej. 20:30), primero sale la main y la extra en la siguiente.
	if !mainRun.Created && local.Hour() >= s.cfg.SecondHour {
		extraRun, err := s.store.PlanRun(ctx, today, tomorrow, dayAfter, model.ReminderSlotExtra, now)
		if err != nil {
			return stats, err
		}
		stats.Planned += extraRun.Planned
	}
	for i := 0; i < s.cfg.BatchSize; i++ {
		if err := ctx.Err(); err != nil {
			return stats, err
		}
		// Hora real del claim: el lease se cuenta desde aquí (no desde el
		// inicio de la pasada, que puede durar minutos) y no se toman
		// entregas nuevas fuera de la ventana ni de otro día.
		claimAt := current()
		if civilDateIn(claimAt, s.cfg.Location) != today || !s.inWindow(claimAt.In(s.cfg.Location)) {
			break
		}
		d, err := s.store.ClaimNext(ctx, claimAt, s.cfg.Lease)
		if err != nil {
			return stats, err
		}
		if d == nil {
			break
		}
		// La entrega tomada no se corta si la pasada se cancela (apagado
		// ordenado, ver ReminderWorker.Stop): termina con su propio plazo.
		workCtx, cancelWork := context.WithTimeout(context.WithoutCancel(ctx), s.cfg.deliveryTimeout())
		outcome := s.process(workCtx, *d, today, current)
		cancelWork()
		// El cierre no depende del contexto de la pasada: si este vence justo
		// tras un envío aceptado, igual hay que registrar `sent` para no
		// reenviar al vencer el lease.
		finishCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), finishTimeout)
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
func (s *EvaluationReminderService) process(ctx context.Context, d model.ReminderDelivery, today string, current func() time.Time) model.ReminderOutcome {
	if d.Attempts > s.cfg.MaxAttempts {
		return model.ReminderOutcome{Status: model.ReminderFailed, Reason: model.ReminderReasonMaxAttempts}
	}
	// Solo se envía el mismo día planificado y dentro de la ventana: nada
	// después de las 22:00 ni al día siguiente (sus evaluaciones se liberan
	// y entran en la siguiente corrida).
	if !s.sendAllowed(d, today, current()) {
		return model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonWindowClosed}
	}
	prefs, err := s.settings.Get(ctx, d.UserID)
	if err != nil {
		return s.retry(d, current(), "settings: "+err.Error())
	}
	if !prefs.EvaluationEmailReminders {
		return model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonDisabled}
	}
	items, err := s.store.ListValidItems(ctx, d.ID)
	if err != nil {
		return s.retry(d, current(), err.Error())
	}
	if len(items) == 0 {
		return model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonNoEvaluations}
	}
	found, err := s.recipients.LookupRecipients(ctx, []string{d.UserID})
	if err != nil {
		return s.retry(d, current(), err.Error())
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
	email, err := BuildReminderEmail(d.SendDate, items)
	if err != nil {
		return model.ReminderOutcome{Status: model.ReminderFailed, Reason: model.ReminderReasonNoEvaluations, Err: err.Error()}
	}
	// Última comprobación con la hora real justo antes de abrir la sesión
	// SMTP: si Auth o la BD tardaron y ya son las 22:00, no se empieza el
	// envío. Un envío ya iniciado no se puede cancelar una vez que el
	// servidor lo aceptó; termina a lo más deliveryTimeout después.
	if !s.sendAllowed(d, today, current()) {
		return model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonWindowClosed}
	}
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
		return s.retry(d, current(), err.Error())
	}
	notified := make([]string, 0, len(items))
	for _, it := range items {
		notified = append(notified, it.GradeID)
	}
	return model.ReminderOutcome{Status: model.ReminderSent, NotifiedGradeIDs: notified}
}

// sendAllowed: la entrega es del día de hoy y la hora at (real) está dentro
// de la ventana de envío.
func (s *EvaluationReminderService) sendAllowed(d model.ReminderDelivery, today string, at time.Time) bool {
	return d.SendDate == today && civilDateIn(at, s.cfg.Location) == today && s.inWindow(at.In(s.cfg.Location))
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
// ctx se cancele. Al cancelarse deja de tomar entregas; la que esté en curso
// termina antes de retornar (ver RunOnce). Solo registra en logs las
// pasadas con actividad.
func (s *EvaluationReminderService) RunWorker(ctx context.Context, interval time.Duration) {
	if interval <= 0 {
		interval = 5 * time.Minute
	}
	run := func() {
		passCtx, cancel := context.WithTimeout(ctx, 2*time.Minute)
		defer cancel()
		stats, err := s.RunOnce(passCtx, s.cfg.Now())
		if err != nil && ctx.Err() == nil {
			log.Printf("evaluation reminders: pasada con error: %v", err)
		}
		if !stats.empty() {
			log.Printf("evaluation reminders: closed=%d planned=%d sent=%d skipped=%d retried=%d failed=%d lost=%d",
				stats.Closed, stats.Planned, stats.Sent, stats.Skipped, stats.Retried, stats.Failed, stats.Lost)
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
			if ctx.Err() != nil {
				return
			}
			run()
		}
	}
}

// ReminderWorker es un worker en ejecución (ver Start).
type ReminderWorker struct {
	cancel context.CancelFunc
	done   chan struct{}
}

// Start lanza RunWorker en una goroutine.
func (s *EvaluationReminderService) Start(interval time.Duration) *ReminderWorker {
	ctx, cancel := context.WithCancel(context.Background())
	w := &ReminderWorker{cancel: cancel, done: make(chan struct{})}
	go func() {
		defer close(w.done)
		s.RunWorker(ctx, interval)
	}()
	return w
}

// Stop detiene el worker de forma ordenada: deja de tomar entregas y espera
// a que termine la que esté en curso, como máximo timeout. true = detenido
// a tiempo. false = se agotó el plazo: el proceso puede salir igual; la
// entrega queda en processing y otro worker la retoma al vencer el lease
// (el fencing por attempts impide que este worker la cierre después).
func (w *ReminderWorker) Stop(timeout time.Duration) bool {
	if w == nil {
		return true
	}
	w.cancel()
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case <-w.done:
		return true
	case <-timer.C:
		return false
	}
}
