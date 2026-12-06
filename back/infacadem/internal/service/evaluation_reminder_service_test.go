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

// planCall registra una llamada a PlanRun.
type planCall struct{ sendDate, tomorrow, dayAfter, slot string }

// memReminderStore simula la BD: corridas una sola vez por (día, slot),
// claim por orden de llegada, fencing por attempts en Finish.
type memReminderStore struct {
	plans        []planCall
	runsDone     map[string]bool
	plannedDates []string // `tomorrow` de cada corrida main ejecutada
	planErr      error
	closeToday   []string // `today` recibido por CloseStale
	queue        []*model.ReminderDelivery
	items        map[string][]model.ReminderItem
	finished     map[string]model.ReminderOutcome
	finishLost   bool
}

func newMemReminderStore() *memReminderStore {
	return &memReminderStore{
		runsDone: map[string]bool{},
		items:    map[string][]model.ReminderItem{},
		finished: map[string]model.ReminderOutcome{},
	}
}

// add encola una delivery del día sendDate con sus ítems.
func (m *memReminderStore) add(id, sendDate string, attempts int, items ...model.ReminderItem) {
	m.queue = append(m.queue, &model.ReminderDelivery{ID: id, UserID: reminderUser, SendDate: sendDate, Slot: model.ReminderSlotMain, Attempts: attempts})
	m.items[id] = items
}

func (m *memReminderStore) PlanRun(_ context.Context, sendDate, tomorrow, dayAfter, slot string, _ time.Time) (model.ReminderPlan, error) {
	if m.planErr != nil {
		return model.ReminderPlan{}, m.planErr
	}
	m.plans = append(m.plans, planCall{sendDate, tomorrow, dayAfter, slot})
	key := sendDate + "|" + slot
	if m.runsDone[key] {
		return model.ReminderPlan{}, nil
	}
	m.runsDone[key] = true
	if slot == model.ReminderSlotMain {
		m.plannedDates = append(m.plannedDates, tomorrow)
	}
	return model.ReminderPlan{Created: true}, nil
}

func (m *memReminderStore) CloseStale(_ context.Context, today string, _ time.Time) (int64, error) {
	m.closeToday = append(m.closeToday, today)
	return 0, nil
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
	return m.items[id], nil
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

// prueba es una evaluación de mañana; hoyItem, una de hoy.
func prueba(subject, name string) model.ReminderItem {
	return model.ReminderItem{GradeID: name, Name: name, SubjectName: subject, Weight: 0.3, Kind: model.ReminderKindTomorrow}
}

func hoyItem(subject, name string) model.ReminderItem {
	it := prueba(subject, name)
	it.Kind = model.ReminderKindToday
	return it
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

// frozenClock: reloj del worker que no avanza. Los tests que inyectan la
// hora en RunOnce lo usan para que el tiempo real transcurrido (que en
// producción sí se suma, ver passClock) no altere los resultados; el paso
// del tiempo se prueba con fakeClock en evaluation_reminder_clock_test.go.
func frozenClock() time.Time { return time.Date(2000, 1, 1, 0, 0, 0, 0, time.UTC) }

func newReminderSvc(store *memReminderStore, settings memSettings, rec *memRecipients, mailer *memMailer) *EvaluationReminderService {
	return NewEvaluationReminderService(store, settings, rec, mailer, EvaluationReminderConfig{Now: frozenClock})
}

func TestReminder_PlanificaSoloDentroDeLaVentana(t *testing.T) {
	store := newMemReminderStore()
	svc := newReminderSvc(store, memSettings{enabled: true}, verified(), &memMailer{})
	run := func(at string) {
		t.Helper()
		if _, err := svc.RunOnce(context.Background(), santiago(t, at)); err != nil {
			t.Fatal(err)
		}
	}
	run("2026-12-04 08:59") // antes de la ventana: nada
	if len(store.plans) != 0 {
		t.Fatalf("antes de las 09:00 no se planifica: %v", store.plans)
	}
	// 09:00 de Chile son las 12:00 UTC.
	if _, err := svc.RunOnce(context.Background(), santiago(t, "2026-12-04 09:00").UTC()); err != nil {
		t.Fatal(err)
	}
	run("2026-12-04 15:00") // main ya hecha y aún no es hora de la extra
	run("2026-12-04 20:00") // extra
	run("2026-12-04 21:59") // ambas hechas: no se repiten
	run("2026-12-04 22:00") // corte: ni siquiera consulta corridas
	run("2026-12-04 23:50")
	want := []planCall{
		{"2026-12-04", "2026-12-05", "2026-12-06", model.ReminderSlotMain},
		{"2026-12-04", "2026-12-05", "2026-12-06", model.ReminderSlotMain},
		{"2026-12-04", "2026-12-05", "2026-12-06", model.ReminderSlotMain},
		{"2026-12-04", "2026-12-05", "2026-12-06", model.ReminderSlotExtra},
		{"2026-12-04", "2026-12-05", "2026-12-06", model.ReminderSlotMain},
		{"2026-12-04", "2026-12-05", "2026-12-06", model.ReminderSlotExtra},
	}
	if len(store.plans) != len(want) {
		t.Fatalf("llamadas a PlanRun: %v", store.plans)
	}
	for i := range want {
		if store.plans[i] != want[i] {
			t.Fatalf("llamada %d = %v, want %v (todas: %v)", i, store.plans[i], want[i], store.plans)
		}
	}
	// CloseStale corre en todas las pasadas, también fuera de la ventana.
	if len(store.closeToday) != 7 {
		t.Fatalf("CloseStale debe correr en cada pasada: %v", store.closeToday)
	}
}

// Si el servicio vuelve tarde (20:30) sin haber hecho la main, la extra no
// sale en la misma pasada: primero la main, la extra en la siguiente.
func TestReminder_ExtraNuncaEnLaMismaPasadaQueLaMain(t *testing.T) {
	store := newMemReminderStore()
	svc := newReminderSvc(store, memSettings{enabled: true}, verified(), &memMailer{})
	if _, err := svc.RunOnce(context.Background(), santiago(t, "2026-12-04 20:30")); err != nil {
		t.Fatal(err)
	}
	if len(store.plans) != 1 || store.plans[0].slot != model.ReminderSlotMain {
		t.Fatalf("primera pasada tardía: solo main, got %v", store.plans)
	}
	if _, err := svc.RunOnce(context.Background(), santiago(t, "2026-12-04 20:35")); err != nil {
		t.Fatal(err)
	}
	if len(store.plans) != 3 || store.plans[2].slot != model.ReminderSlotExtra {
		t.Fatalf("segunda pasada: extra, got %v", store.plans)
	}
}

func TestReminder_HorarioInvalidoUsaElPorDefecto(t *testing.T) {
	cfg := EvaluationReminderConfig{SendHour: 21, SecondHour: 20, CutoffHour: 22}.withDefaults()
	if cfg.SendHour != 9 || cfg.SecondHour != 20 || cfg.CutoffHour != 22 {
		t.Fatalf("horario inválido debe volver a 9/20/22: %+v", cfg)
	}
	cfg = EvaluationReminderConfig{SendHour: 8, SecondHour: 18, CutoffHour: 21}.withDefaults()
	if cfg.SendHour != 8 || cfg.SecondHour != 18 || cfg.CutoffHour != 21 {
		t.Fatalf("horario válido se respeta: %+v", cfg)
	}
	for _, h := range [][3]int{{0, 20, 22}, {9, 9, 22}, {9, 22, 22}, {9, 20, 25}} {
		if ValidReminderHours(h[0], h[1], h[2]) {
			t.Fatalf("%v no es válido", h)
		}
	}
}

func TestReminder_EnviaUnResumenPorDelivery(t *testing.T) {
	store := newMemReminderStore()
	store.add("d1", "2026-12-04", 0, prueba("Cálculo II", "Prueba 1"), prueba("Física", "Control 2"))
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
	if got := store.finished["d1"]; got.Status != model.ReminderSent || strings.Join(got.NotifiedGradeIDs, ",") != "Prueba 1,Control 2" {
		t.Fatalf("debe quedar sent con ambas evaluaciones notificadas: %+v", got)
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
		{"preferencia desactivada", "2026-12-04", memSettings{enabled: false}, verified(), []model.ReminderItem{prueba("A", "P1")}, model.ReminderReasonDisabled},
		{"sin evaluaciones vigentes", "2026-12-04", memSettings{enabled: true}, verified(), nil, model.ReminderReasonNoEvaluations},
		{"correo sin verificar", "2026-12-04", memSettings{enabled: true}, &memRecipients{users: map[string]identity.Recipient{
			reminderUser: {UserID: reminderUser, Email: "ana@example.com"},
		}}, []model.ReminderItem{prueba("A", "P1")}, model.ReminderReasonUnverified},
		{"usuario eliminado", "2026-12-04", memSettings{enabled: true}, &memRecipients{}, []model.ReminderItem{prueba("A", "P1")}, model.ReminderReasonUserNotFound},
		{"sin correo", "2026-12-04", memSettings{enabled: true}, &memRecipients{users: map[string]identity.Recipient{
			reminderUser: {UserID: reminderUser, EmailVerified: true},
		}}, []model.ReminderItem{prueba("A", "P1")}, model.ReminderReasonNoEmail},
		{"entrega de otro día", "2026-12-03", memSettings{enabled: true}, verified(), []model.ReminderItem{prueba("A", "P1")}, model.ReminderReasonWindowClosed},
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
		store.add("d1", "2026-12-04", attempts, prueba("A", "P1"))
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
	store.add("d1", "2026-12-04", 4, prueba("A", "P1"))
	mailer := &memMailer{err: &mail.SMTPError{Stage: "dial"}}
	if _, err := newReminderSvc(store, memSettings{enabled: true}, verified(), mailer).RunOnce(context.Background(), now); err != nil {
		t.Fatal(err)
	}
	if got := store.finished["d1"]; got.Status != model.ReminderFailed || got.Reason != model.ReminderReasonMaxAttempts || got.Err == "" {
		t.Fatalf("debe agotar los intentos: %+v", got)
	}
	// Retomada tras una caída en el último intento (attempts ya > máximo).
	store = newMemReminderStore()
	store.add("d1", "2026-12-04", 5, prueba("A", "P1"))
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
	store.add("d1", "2026-12-04", 0, prueba("A", "P1"))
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
	store.add("d1", "2026-12-04", 0, prueba("A", "P1"))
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
	email, err := BuildReminderEmail("2026-12-06", []model.ReminderItem{
		{Name: "<script>alert(1)</script>", SubjectName: "Redes & Datos", Weight: 0.125, Kind: model.ReminderKindTomorrow},
		{Name: "Lab 3", SubjectName: "Química", ParentName: &parent, IsFinalExam: true, Kind: model.ReminderKindTomorrow},
	})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(email.HTML, "<script>") || !strings.Contains(email.HTML, "Redes &amp; Datos") {
		t.Fatalf("el HTML debe escapar datos del usuario:\n%s", email.HTML)
	}
	for _, want := range []string{"Mañana, lunes 7 de diciembre:", "(12,5 %)", "Laboratorios › Lab 3 (examen final)"} {
		if !strings.Contains(email.Text, want) {
			t.Fatalf("falta %q en:\n%s", want, email.Text)
		}
	}
	if email.Subject != "Recordatorio: mañana tienes 2 evaluaciones" || strings.Contains(email.Text, "Hoy") {
		t.Fatalf("solo mañana: %q\n%s", email.Subject, email.Text)
	}
	single, _ := BuildReminderEmail("2026-12-06", []model.ReminderItem{{Name: "P1", SubjectName: "A", Kind: model.ReminderKindTomorrow}})
	if single.Subject != "Recordatorio: mañana tienes 1 evaluación" {
		t.Fatalf("singular: %q", single.Subject)
	}
}

// Una evaluación de hoy (agregada después del corte de ayer) se anuncia como
// "Hoy" con la fecha del día, nunca con el formato de "mañana".
func TestBuildReminderEmail_HoyYManana(t *testing.T) {
	onlyToday, err := BuildReminderEmail("2026-12-06", []model.ReminderItem{{Name: "Quiz", SubjectName: "Física", Kind: model.ReminderKindToday}})
	if err != nil {
		t.Fatal(err)
	}
	if onlyToday.Subject != "Recordatorio: hoy tienes 1 evaluación" ||
		!strings.Contains(onlyToday.Text, "Hoy, domingo 6 de diciembre:") ||
		strings.Contains(strings.ToLower(onlyToday.Text+onlyToday.Subject+onlyToday.HTML), "mañana") {
		t.Fatalf("solo hoy no debe mencionar mañana: %q\n%s", onlyToday.Subject, onlyToday.Text)
	}
	both, err := BuildReminderEmail("2026-12-31", []model.ReminderItem{
		{Name: "Certamen", SubjectName: "Cálculo", Kind: model.ReminderKindTomorrow},
		{Name: "Quiz", SubjectName: "Física", Kind: model.ReminderKindToday},
		{Name: "Control", SubjectName: "Química", Kind: model.ReminderKindToday},
	})
	if err != nil {
		t.Fatal(err)
	}
	if both.Subject != "Recordatorio: tienes 2 evaluaciones hoy y 1 evaluación mañana" {
		t.Fatalf("asunto mixto: %q", both.Subject)
	}
	hoy := strings.Index(both.Text, "Hoy, jueves 31 de diciembre:")
	man := strings.Index(both.Text, "Mañana, viernes 1 de enero:")
	if hoy < 0 || man < 0 || hoy > man || strings.Index(both.Text, "Quiz") > man || strings.Index(both.Text, "Certamen") < man {
		t.Fatalf("secciones hoy (primero) y mañana (cambio de año):\n%s", both.Text)
	}
	if _, err := BuildReminderEmail("2026-12-06", []model.ReminderItem{{Name: "X", SubjectName: "Y", Kind: "ayer"}}); err == nil {
		t.Fatal("tipo desconocido debe fallar")
	}
	if _, err := BuildReminderEmail("2026-12-06", nil); err == nil {
		t.Fatal("sin evaluaciones debe fallar")
	}
}
