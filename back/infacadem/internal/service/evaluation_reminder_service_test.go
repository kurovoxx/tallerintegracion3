package service

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/identity"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/mail"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

const reminderUser = "11111111-1111-4111-8111-111111111111"

// memReminderStore simula la tabla de deliveries: claim por orden de
// llegada, fencing por attempts en Finish.
type memReminderStore struct {
	plannedDates []string
	planErr      error
	queue        []*model.ReminderDelivery
	items        map[string][]model.ReminderItem
	itemsErr     error
	finished     map[string]model.ReminderOutcome
	finishLost   bool
}

func newMemReminderStore() *memReminderStore {
	return &memReminderStore{items: map[string][]model.ReminderItem{}, finished: map[string]model.ReminderOutcome{}}
}

func (m *memReminderStore) add(id, date string, attempts int, items ...model.ReminderItem) {
	m.queue = append(m.queue, &model.ReminderDelivery{ID: id, UserID: reminderUser, EvaluationDate: date, Attempts: attempts})
	m.items[id] = items
}

func (m *memReminderStore) PlanDay(_ context.Context, date string, _ time.Time) (int64, error) {
	m.plannedDates = append(m.plannedDates, date)
	return 0, m.planErr
}

func (m *memReminderStore) ClaimNext(context.Context, time.Time, time.Duration) (*model.ReminderDelivery, error) {
	if len(m.queue) == 0 {
		return nil, nil
	}
	d := *m.queue[0]
	m.queue = m.queue[1:]
	d.Attempts++
	return &d, nil
}

func (m *memReminderStore) ListValidItems(_ context.Context, id string) ([]model.ReminderItem, error) {
	return m.items[id], m.itemsErr
}

func (m *memReminderStore) Finish(_ context.Context, d model.ReminderDelivery, out model.ReminderOutcome) (bool, error) {
	if m.finishLost {
		return false, nil
	}
	m.finished[d.ID] = out
	return true, nil
}

type memSettings struct {
	enabled bool
	err     error
}

func (m memSettings) Get(context.Context, string) (model.NotificationSettings, error) {
	return model.NotificationSettings{EvaluationEmailReminders: m.enabled}, m.err
}

func (m memSettings) SetEvaluationEmailReminders(context.Context, string, bool) (model.NotificationSettings, error) {
	return model.NotificationSettings{}, nil
}

type memRecipients struct {
	users map[string]identity.Recipient
	err   error
	calls int
}

func (m *memRecipients) LookupRecipients(_ context.Context, ids []string) (map[string]identity.Recipient, error) {
	m.calls++
	if m.err != nil {
		return nil, m.err
	}
	out := map[string]identity.Recipient{}
	for _, id := range ids {
		if r, ok := m.users[id]; ok {
			out[id] = r
		}
	}
	return out, nil
}

type memMailer struct {
	sent []mail.Message
	err  error
}

func (m *memMailer) Send(_ context.Context, msg mail.Message) error {
	if m.err != nil {
		return m.err
	}
	m.sent = append(m.sent, msg)
	return nil
}

func (m *memMailer) FromDomain() string { return "example.com" }

func verified() *memRecipients {
	return &memRecipients{users: map[string]identity.Recipient{
		reminderUser: {UserID: reminderUser, Email: "ana@example.com", EmailVerified: true},
	}}
}

func prueba(subject, name string) model.ReminderItem {
	return model.ReminderItem{GradeID: name, Name: name, SubjectName: subject, Weight: 0.3}
}

// santiago devuelve un instante en hora de Chile (diciembre: UTC-3).
func santiago(t *testing.T, value string) time.Time {
	t.Helper()
	ts, err := time.ParseInLocation("2006-01-02 15:04", value, SantiagoLocation())
	if err != nil {
		t.Fatal(err)
	}
	return ts
}

func newReminderSvc(store *memReminderStore, settings memSettings, rec *memRecipients, mailer *memMailer) *EvaluationReminderService {
	return NewEvaluationReminderService(store, settings, rec, mailer, EvaluationReminderConfig{SendHour: 9})
}

func TestReminder_PlanificaSoloDesdeLas9DeChile(t *testing.T) {
	store := newMemReminderStore()
	svc := newReminderSvc(store, memSettings{enabled: true}, verified(), &memMailer{})
	if _, err := svc.RunOnce(context.Background(), santiago(t, "2026-12-04 08:59")); err != nil {
		t.Fatal(err)
	}
	if len(store.plannedDates) != 0 {
		t.Fatalf("antes de las 09:00 no se planifica: %v", store.plannedDates)
	}
	// 09:00 de Chile son las 12:00 UTC: el día siguiente es el 5 local.
	if _, err := svc.RunOnce(context.Background(), santiago(t, "2026-12-04 09:00").UTC()); err != nil {
		t.Fatal(err)
	}
	// 23:30 de Chile ya es el día 5 en UTC: igual planifica el 5.
	if _, err := svc.RunOnce(context.Background(), santiago(t, "2026-12-04 23:30").UTC()); err != nil {
		t.Fatal(err)
	}
	if strings.Join(store.plannedDates, ",") != "2026-12-05,2026-12-05" {
		t.Fatalf("debe planificar el día siguiente en hora de Chile: %v", store.plannedDates)
	}
}

func TestReminder_EnviaUnResumenPorDelivery(t *testing.T) {
	store := newMemReminderStore()
	store.add("d1", "2026-12-05", 0, prueba("Cálculo II", "Prueba 1"), prueba("Física", "Control 2"))
	mailer := &memMailer{}
	svc := newReminderSvc(store, memSettings{enabled: true}, verified(), mailer)
	stats, err := svc.RunOnce(context.Background(), santiago(t, "2026-12-04 09:05"))
	if err != nil || stats.Sent != 1 {
		t.Fatalf("stats=%+v err=%v", stats, err)
	}
	if len(mailer.sent) != 1 {
		t.Fatalf("un solo correo para dos evaluaciones, hubo %d", len(mailer.sent))
	}
	msg := mailer.sent[0]
	if msg.To != "ana@example.com" || msg.MessageID != "evaluation-reminder-d1@example.com" {
		t.Fatalf("destinatario o Message-ID: %+v", msg)
	}
	if msg.Subject != "Recordatorio: mañana tienes 2 evaluaciones" ||
		!strings.Contains(msg.Text, "sábado 5 de diciembre") ||
		!strings.Contains(msg.Text, "Cálculo II: Prueba 1 (30 %)") {
		t.Fatalf("contenido inesperado:\n%s\n%s", msg.Subject, msg.Text)
	}
	if store.finished["d1"].Status != model.ReminderSent {
		t.Fatalf("debe quedar sent: %+v", store.finished["d1"])
	}
}

func TestReminder_EstadosFinalesSinEnvio(t *testing.T) {
	cases := []struct {
		name     string
		date     string
		settings memSettings
		rec      *memRecipients
		items    []model.ReminderItem
		reason   string
	}{
		{"preferencia desactivada", "2026-12-05", memSettings{enabled: false}, verified(), []model.ReminderItem{prueba("A", "P1")}, model.ReminderReasonDisabled},
		{"sin evaluaciones vigentes", "2026-12-05", memSettings{enabled: true}, verified(), nil, model.ReminderReasonNoEvaluations},
		{"correo sin verificar", "2026-12-05", memSettings{enabled: true}, &memRecipients{users: map[string]identity.Recipient{
			reminderUser: {UserID: reminderUser, Email: "ana@example.com"},
		}}, []model.ReminderItem{prueba("A", "P1")}, model.ReminderReasonUnverified},
		{"usuario eliminado", "2026-12-05", memSettings{enabled: true}, &memRecipients{}, []model.ReminderItem{prueba("A", "P1")}, model.ReminderReasonUserNotFound},
		{"sin correo", "2026-12-05", memSettings{enabled: true}, &memRecipients{users: map[string]identity.Recipient{
			reminderUser: {UserID: reminderUser, EmailVerified: true},
		}}, []model.ReminderItem{prueba("A", "P1")}, model.ReminderReasonNoEmail},
		{"fecha ya llegó", "2026-12-04", memSettings{enabled: true}, verified(), []model.ReminderItem{prueba("A", "P1")}, model.ReminderReasonExpired},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			store := newMemReminderStore()
			store.add("d1", tc.date, 0, tc.items...)
			mailer := &memMailer{}
			stats, err := newReminderSvc(store, tc.settings, tc.rec, mailer).RunOnce(context.Background(), santiago(t, "2026-12-04 10:00"))
			if err != nil || stats.Skipped != 1 {
				t.Fatalf("stats=%+v err=%v", stats, err)
			}
			got := store.finished["d1"]
			if got.Status != model.ReminderSkipped || got.Reason != tc.reason || len(mailer.sent) != 0 {
				t.Fatalf("esperaba skipped/%s sin correo, got %+v (%d correos)", tc.reason, got, len(mailer.sent))
			}
		})
	}
}

func TestReminder_ReintentosConBackoffYAgotamiento(t *testing.T) {
	now := santiago(t, "2026-12-04 10:00")
	for attempts, wantWait := range map[int]time.Duration{0: 5 * time.Minute, 1: 10 * time.Minute, 2: 20 * time.Minute, 3: 40 * time.Minute} {
		store := newMemReminderStore()
		store.add("d1", "2026-12-05", attempts, prueba("A", "P1"))
		rec := &memRecipients{err: errors.New("auth caído")}
		if _, err := newReminderSvc(store, memSettings{enabled: true}, rec, &memMailer{}).RunOnce(context.Background(), now); err != nil {
			t.Fatal(err)
		}
		got := store.finished["d1"]
		if got.Status != model.ReminderPending || got.NextAttemptAt == nil || got.NextAttemptAt.Sub(now) != wantWait {
			t.Fatalf("intento %d: esperaba pending en %s, got %+v", attempts+1, wantWait, got)
		}
	}
	// Quinto intento fallido: failed con el motivo.
	store := newMemReminderStore()
	store.add("d1", "2026-12-05", 4, prueba("A", "P1"))
	mailer := &memMailer{err: &mail.SMTPError{Stage: "dial"}}
	if _, err := newReminderSvc(store, memSettings{enabled: true}, verified(), mailer).RunOnce(context.Background(), now); err != nil {
		t.Fatal(err)
	}
	if got := store.finished["d1"]; got.Status != model.ReminderFailed || got.Reason != model.ReminderReasonMaxAttempts || got.Err == "" {
		t.Fatalf("debe agotar los intentos: %+v", got)
	}
	// Retomada tras una caída en el último intento (attempts ya > máximo).
	store = newMemReminderStore()
	store.add("d1", "2026-12-05", 5, prueba("A", "P1"))
	mailer = &memMailer{}
	if _, err := newReminderSvc(store, memSettings{enabled: true}, verified(), mailer).RunOnce(context.Background(), now); err != nil {
		t.Fatal(err)
	}
	if got := store.finished["d1"]; got.Status != model.ReminderFailed || len(mailer.sent) != 0 {
		t.Fatalf("sobre el máximo no se envía: %+v", got)
	}
}

func TestReminder_RechazoPermanenteNoReintenta(t *testing.T) {
	store := newMemReminderStore()
	store.add("d1", "2026-12-05", 0, prueba("A", "P1"))
	mailer := &memMailer{err: &mail.SMTPError{Stage: "rcpt", Code: 550}}
	stats, err := newReminderSvc(store, memSettings{enabled: true}, verified(), mailer).RunOnce(context.Background(), santiago(t, "2026-12-04 10:00"))
	if err != nil || stats.Failed != 1 {
		t.Fatalf("stats=%+v err=%v", stats, err)
	}
	if got := store.finished["d1"]; got.Reason != model.ReminderReasonRejected {
		t.Fatalf("got %+v", got)
	}
}

func TestReminder_DeliveryRetomadaPorOtroWorker(t *testing.T) {
	store := newMemReminderStore()
	store.finishLost = true
	store.add("d1", "2026-12-05", 0, prueba("A", "P1"))
	stats, err := newReminderSvc(store, memSettings{enabled: true}, verified(), &memMailer{}).RunOnce(context.Background(), santiago(t, "2026-12-04 10:00"))
	if err != nil || stats.Lost != 1 || stats.Sent != 0 {
		t.Fatalf("stats=%+v err=%v", stats, err)
	}
}

func TestReminder_ErrorDePlanificacionSeInforma(t *testing.T) {
	store := newMemReminderStore()
	store.planErr = errors.New("db down")
	if _, err := newReminderSvc(store, memSettings{enabled: true}, verified(), &memMailer{}).RunOnce(context.Background(), santiago(t, "2026-12-04 10:00")); err == nil {
		t.Fatal("un fallo al planificar debe devolverse")
	}
}

func TestBuildReminderEmail_EscapaYFormatea(t *testing.T) {
	parent := "Laboratorios"
	email := BuildReminderEmail("2026-12-07", []model.ReminderItem{
		{Name: "<script>alert(1)</script>", SubjectName: "Redes & Datos", Weight: 0.125},
		{Name: "Lab 3", SubjectName: "Química", ParentName: &parent, IsFinalExam: true},
	})
	if strings.Contains(email.HTML, "<script>") || !strings.Contains(email.HTML, "Redes &amp; Datos") {
		t.Fatalf("el HTML debe escapar datos del usuario:\n%s", email.HTML)
	}
	for _, want := range []string{"lunes 7 de diciembre", "(12,5 %)", "Laboratorios › Lab 3 (examen final)"} {
		if !strings.Contains(email.Text, want) {
			t.Fatalf("falta %q en:\n%s", want, email.Text)
		}
	}
	single := BuildReminderEmail("2026-12-07", []model.ReminderItem{{Name: "P1", SubjectName: "A"}})
	if single.Subject != "Recordatorio: mañana tienes 1 evaluación" || !strings.Contains(single.Text, "tienes esta evaluación:") {
		t.Fatalf("singular: %q / %q", single.Subject, single.Text)
	}
}
