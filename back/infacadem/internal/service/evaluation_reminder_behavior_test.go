package service

// Tests de comportamiento del worker de recordatorios (5_4_4) contra
// Postgres real: servicio y repositorio reales, reloj inyectado, correo y
// Auth simulados.
//
// Opt-in con ACADEMIC_TEST_DATABASE_URL (BD dedicada y vacía, ver
// repository/academic_repository_test.go). El schema se crea aplicando las
// migraciones reales de db/migrations en orden y se elimina al terminar.
// Correr con -p 1 (comparte el schema academic con otros tests).

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/identity"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/mail"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/repository"
)

const (
	behUserA = "aaaaaaaa-1111-4111-8111-111111111111"
	behUserB = "bbbbbbbb-2222-4222-8222-222222222222"
)

// recordingMailer guarda cada correo aceptado; fail decide si un envío
// falla (nil = acepta). Seguro para usar desde varias réplicas.
type recordingMailer struct {
	mu   sync.Mutex
	sent []mail.Message
	fail func(mail.Message) error
}

func (m *recordingMailer) Send(_ context.Context, msg mail.Message) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.fail != nil {
		if err := m.fail(msg); err != nil {
			return err
		}
	}
	m.sent = append(m.sent, msg)
	return nil
}

func (m *recordingMailer) FromDomain() string { return "example.com" }

func (m *recordingMailer) to(addr string) []mail.Message {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []mail.Message
	for _, msg := range m.sent {
		if msg.To == addr {
			out = append(out, msg)
		}
	}
	return out
}

// lockedRecipients es memRecipients seguro para varias réplicas.
type lockedRecipients struct {
	mu    sync.Mutex
	users map[string]identity.Recipient
}

func (l *lockedRecipients) LookupRecipients(_ context.Context, ids []string) (map[string]identity.Recipient, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	out := map[string]identity.Recipient{}
	for _, id := range ids {
		if r, ok := l.users[id]; ok {
			out[id] = r
		}
	}
	return out, nil
}

func (l *lockedRecipients) setVerified(id string, v bool) {
	l.mu.Lock()
	defer l.mu.Unlock()
	r := l.users[id]
	r.EmailVerified = v
	l.users[id] = r
}

type behHarness struct {
	t        *testing.T
	pool     *pgxpool.Pool
	mailer   *recordingMailer
	rec      *lockedRecipients
	settings *repository.NotificationSettingsRepository
	svc      *EvaluationReminderService
	subjects map[string]string
}

func behaviorPool(t *testing.T) *pgxpool.Pool {
	t.Helper()
	url := os.Getenv("ACADEMIC_TEST_DATABASE_URL")
	if url == "" {
		t.Skip("ACADEMIC_TEST_DATABASE_URL not configured")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	var exists bool
	if err := pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'academic')`).Scan(&exists); err != nil || exists {
		pool.Close()
		t.Fatalf("requiere una BD de prueba sin schema academic (exists=%v err=%v)", exists, err)
	}
	t.Cleanup(func() {
		_, _ = pool.Exec(context.Background(), `DROP SCHEMA IF EXISTS academic CASCADE`)
		pool.Close()
	})
	files, err := filepath.Glob(filepath.Join("..", "..", "db", "migrations", "*.sql"))
	if err != nil || len(files) == 0 {
		t.Fatalf("migraciones: %v %v", files, err)
	}
	sort.Strings(files)
	for _, f := range files {
		sql, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, string(sql)); err != nil {
			t.Fatalf("migración %s: %v", filepath.Base(f), err)
		}
	}
	return pool
}

func newBehHarness(t *testing.T) *behHarness {
	t.Helper()
	pool := behaviorPool(t)
	h := &behHarness{
		t:      t,
		pool:   pool,
		mailer: &recordingMailer{},
		rec: &lockedRecipients{users: map[string]identity.Recipient{
			behUserA: {UserID: behUserA, Email: "ana@example.com", EmailVerified: true},
			behUserB: {UserID: behUserB, Email: "beto@example.com", EmailVerified: true},
		}},
		settings: repository.NewNotificationSettingsRepository(pool),
		subjects: map[string]string{},
	}
	h.svc = h.newWorker()
	return h
}

// newWorker crea otra réplica (o un worker reiniciado) sobre la misma BD.
func (h *behHarness) newWorker() *EvaluationReminderService {
	return NewEvaluationReminderService(newReminderRepo(h), h.settings, h.rec, h.mailer, EvaluationReminderConfig{Now: frozenClock})
}

func newReminderRepo(h *behHarness) *repository.EvaluationReminderRepository {
	return repository.NewEvaluationReminderRepository(h.pool)
}

func (h *behHarness) exec(sql string, args ...any) {
	h.t.Helper()
	if _, err := h.pool.Exec(context.Background(), sql, args...); err != nil {
		h.t.Fatalf("%s: %v", sql, err)
	}
}

func (h *behHarness) subject(user string) string {
	h.t.Helper()
	if id, ok := h.subjects[user]; ok {
		return id
	}
	var cur, sub string
	ctx := context.Background()
	if err := h.pool.QueryRow(ctx, `INSERT INTO academic.curricula (user_id, name) VALUES ($1, 'Malla') RETURNING id`, user).Scan(&cur); err != nil {
		h.t.Fatal(err)
	}
	if err := h.pool.QueryRow(ctx, `INSERT INTO academic.subjects (curriculum_id, name) VALUES ($1, 'Cálculo') RETURNING id`, cur).Scan(&sub); err != nil {
		h.t.Fatal(err)
	}
	h.subjects[user] = sub
	return sub
}

// grade agrega una evaluación pendiente del usuario para date (yyyy-MM-dd).
func (h *behHarness) grade(user, name, date string) string {
	h.t.Helper()
	var id string
	if err := h.pool.QueryRow(context.Background(), `
		INSERT INTO academic.grades (subject_id, name, weight, scheduled_date)
		VALUES ($1, $2, 0.2, $3::date) RETURNING id`, h.subject(user), name, date).Scan(&id); err != nil {
		h.t.Fatal(err)
	}
	return id
}

// at ejecuta una pasada del worker principal a la hora de Chile indicada.
func (h *behHarness) at(local string) RunStats {
	h.t.Helper()
	return h.runWith(h.svc, local)
}

func (h *behHarness) runWith(svc *EvaluationReminderService, local string) RunStats {
	h.t.Helper()
	stats, err := svc.RunOnce(context.Background(), santiago(h.t, local))
	if err != nil {
		h.t.Fatalf("RunOnce %s: %v", local, err)
	}
	return stats
}

// every ejecuta pasadas cada `step` entre from y to (incluidos).
func (h *behHarness) every(from, to string, step time.Duration) {
	h.t.Helper()
	for at := santiago(h.t, from); !at.After(santiago(h.t, to)); at = at.Add(step) {
		if _, err := h.svc.RunOnce(context.Background(), at); err != nil {
			h.t.Fatalf("RunOnce %s: %v", at, err)
		}
	}
}

func (h *behHarness) mails(addr string) []mail.Message { return h.mailer.to(addr) }

// expectMails comprueba la cantidad de correos de addr y que el último
// contenga (o no) los textos dados.
func (h *behHarness) expectMails(addr string, n int, contains []string, absent []string) {
	h.t.Helper()
	got := h.mails(addr)
	if len(got) != n {
		subjects := make([]string, len(got))
		for i, m := range got {
			subjects[i] = m.Subject
		}
		h.t.Fatalf("%s: %d correos, want %d: %v", addr, len(got), n, subjects)
	}
	if n == 0 {
		return
	}
	last := got[n-1]
	for _, s := range contains {
		if !strings.Contains(last.Text, s) && !strings.Contains(last.Subject, s) {
			h.t.Fatalf("%s: el último correo no contiene %q:\n%s\n%s", addr, s, last.Subject, last.Text)
		}
	}
	for _, s := range absent {
		if strings.Contains(last.Text, s) {
			h.t.Fatalf("%s: el último correo no debía contener %q:\n%s", addr, s, last.Text)
		}
	}
}

// 1 + 12: evaluaciones existentes antes de las 09:00, varias por usuario:
// nada antes de la hora y un único resumen a las 09:00.
func TestReminderBehavior_ResumenPrincipal(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Prueba 1", "2026-12-06")
	h.grade(behUserA, "Control 2", "2026-12-06")
	h.grade(behUserA, "Tarea", "2026-12-06")
	h.grade(behUserB, "Certamen", "2026-12-06")
	h.grade(behUserA, "Pasado mañana", "2026-12-07")
	h.every("2026-12-05 07:00", "2026-12-05 08:55", 5*time.Minute)
	h.expectMails("ana@example.com", 0, nil, nil)
	h.at("2026-12-05 09:00")
	// Ventana de tres días: la de pasado mañana va en su propia sección.
	h.expectMails("ana@example.com", 1, []string{"tienes 3 evaluaciones mañana y 1 evaluación pasado mañana", "Mañana, domingo 6 de diciembre:", "Pasado mañana, lunes 7 de diciembre:", "Prueba 1", "Control 2", "Tarea", "Pasado mañana"}, []string{"Hoy"})
	h.expectMails("beto@example.com", 1, []string{"mañana tienes 1 evaluación", "Certamen"}, nil)
	h.every("2026-12-05 09:05", "2026-12-05 19:55", 5*time.Minute)
	h.expectMails("ana@example.com", 1, nil, nil)
}

// 2, 3, 8 y 13: lo agregado después de las 09:00 para mañana se acumula en
// un único resumen adicional desde las 20:00, sin repetir lo ya notificado.
func TestReminderBehavior_ResumenAdicionalAcumula(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Temprana", "2026-12-06")
	h.at("2026-12-05 09:00")
	h.expectMails("ana@example.com", 1, []string{"Temprana"}, nil)
	h.at("2026-12-05 10:00")
	h.grade(behUserA, "Agregada 10:00", "2026-12-06")
	h.every("2026-12-05 10:00", "2026-12-05 12:55", 5*time.Minute)
	h.grade(behUserA, "Agregada 13:00", "2026-12-06")
	h.every("2026-12-05 13:00", "2026-12-05 16:55", 5*time.Minute)
	h.grade(behUserA, "Agregada 17:00", "2026-12-06")
	h.every("2026-12-05 17:00", "2026-12-05 19:55", 5*time.Minute)
	h.expectMails("ana@example.com", 1, nil, nil) // nada inmediato
	h.at("2026-12-05 20:00")
	h.expectMails("ana@example.com", 2, []string{"mañana tienes 3 evaluaciones", "Agregada 10:00", "Agregada 13:00", "Agregada 17:00"}, []string{"Temprana"})
	h.every("2026-12-05 20:05", "2026-12-05 21:55", 5*time.Minute)
	h.expectMails("ana@example.com", 2, nil, nil)
	// Deduplicación DIARIA (009): al día siguiente las cuatro vuelven a
	// aparecer una sola vez, ahora como "hoy", y no se repiten a las 20:00.
	h.every("2026-12-06 09:00", "2026-12-06 21:55", 30*time.Minute)
	h.expectMails("ana@example.com", 3, []string{"hoy tienes 4 evaluaciones", "Hoy, domingo 6 de diciembre:", "Temprana", "Agregada 10:00", "Agregada 13:00", "Agregada 17:00"}, []string{"Mañana,"})
}

// 4: 21:59 con la extra ya enviada → pasa a la main del día siguiente como
// "hoy". Si la extra todavía no había salido (servicio caído desde las
// 19:00), la pasada de las 21:59 sí la envía.
func TestReminderBehavior_Agregada2159(t *testing.T) {
	t.Run("extra ya enviada", func(t *testing.T) {
		h := newBehHarness(t)
		h.grade(behUserA, "Temprana", "2026-12-06")
		h.at("2026-12-05 09:00")
		h.grade(behUserA, "Tarde 15:00", "2026-12-06")
		h.at("2026-12-05 20:00")
		h.expectMails("ana@example.com", 2, []string{"Tarde 15:00"}, nil)
		h.grade(behUserA, "A las 21:59", "2026-12-06")
		h.at("2026-12-05 21:59")
		h.every("2026-12-05 22:00", "2026-12-06 08:55", 5*time.Minute)
		h.expectMails("ana@example.com", 2, nil, nil)
		h.at("2026-12-06 09:00")
		// La de las 21:59 no salió ayer y sale hoy; las ya avisadas ayer
		// también vuelven (otro día de envío), todas en la sección Hoy.
		h.expectMails("ana@example.com", 3, []string{"Recordatorio: hoy tienes 3 evaluaciones", "Hoy, domingo 6 de diciembre:", "A las 21:59", "Temprana", "Tarde 15:00"}, []string{"Mañana,"})
	})
	t.Run("extra pendiente", func(t *testing.T) {
		h := newBehHarness(t)
		h.grade(behUserA, "Temprana", "2026-12-06")
		h.at("2026-12-05 09:00")
		h.at("2026-12-05 18:55") // última pasada antes de la caída
		h.grade(behUserA, "A las 21:59", "2026-12-06")
		h.at("2026-12-05 21:59") // vuelve a las 21:59: corre la extra
		h.expectMails("ana@example.com", 2, []string{"A las 21:59", "Mañana"}, nil)
	})
}

// 5, 6 y 7: agregadas a las 22:00, 22:01 o 23:50 → nada de noche; al día
// siguiente a las 09:00 un correo que las anuncia como de HOY.
func TestReminderBehavior_AgregadaDespuesDelCorte(t *testing.T) {
	for _, added := range []string{"22:00", "22:01", "23:50"} {
		t.Run(added, func(t *testing.T) {
			h := newBehHarness(t)
			h.grade(behUserA, "Temprana", "2026-12-06")
			h.at("2026-12-05 09:00")
			h.at("2026-12-05 20:00") // extra sin contenido para Ana
			h.at("2026-12-05 " + added)
			h.grade(behUserA, "Agregada "+added, "2026-12-06")
			h.every("2026-12-05 "+added, "2026-12-06 08:59", time.Minute)
			h.expectMails("ana@example.com", 1, nil, nil)
			h.at("2026-12-06 09:00")
			// Nada de noche; a las 09:00 la agregada tarde y la ya avisada
			// ayer (deduplicación diaria) salen como de hoy.
			h.expectMails("ana@example.com", 2, []string{"Recordatorio: hoy tienes 2 evaluaciones", "Hoy, domingo 6 de diciembre:", "Agregada " + added, "Temprana"}, []string{"Mañana,"})
		})
	}
}

// La main del día mezcla lo pendiente de hoy (agregado tras el corte) con lo
// de mañana, en un solo correo con ambas secciones.
func TestReminderBehavior_HoyYMananaEnElMismoResumen(t *testing.T) {
	h := newBehHarness(t)
	h.at("2026-12-05 21:00")
	h.at("2026-12-05 22:30")
	h.grade(behUserA, "Quiz nocturno", "2026-12-06")
	h.grade(behUserA, "Certamen lunes", "2026-12-07")
	h.at("2026-12-06 09:00")
	h.expectMails("ana@example.com", 1, []string{"tienes 1 evaluación hoy y 1 evaluación mañana", "Hoy, domingo 6 de diciembre:", "Mañana, lunes 7 de diciembre:", "Quiz nocturno", "Certamen lunes"}, nil)
	text := h.mails("ana@example.com")[0].Text
	if strings.Index(text, "Quiz nocturno") > strings.Index(text, "Mañana, lunes") {
		t.Fatalf("la de hoy debe ir en la sección Hoy:\n%s", text)
	}
}

// 9: agregada después de las 09:00 para el mismo día → no se envía (la extra
// solo lleva evaluaciones de mañana) ni genera un tercer correo.
func TestReminderBehavior_AgregadaTardeParaHoy(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Mañana", "2026-12-06")
	h.at("2026-12-05 09:00")
	h.grade(behUserA, "Hoy mismo", "2026-12-05")
	h.grade(behUserA, "Tardía mañana", "2026-12-06")
	h.every("2026-12-05 09:05", "2026-12-05 21:55", 5*time.Minute)
	h.expectMails("ana@example.com", 2, []string{"Tardía mañana"}, []string{"Hoy mismo"})
	h.every("2026-12-06 09:00", "2026-12-06 21:55", 30*time.Minute)
	for _, m := range h.mails("ana@example.com") {
		if strings.Contains(m.Text, "Hoy mismo") {
			t.Fatalf("la evaluación de hoy agregada tarde no se notifica: %s", m.Text)
		}
	}
}

// 10: preferencia desactivada → nada; reactivada antes de la extra → la
// extra considera lo que no se notificó.
func TestReminderBehavior_ReactivacionDePreferencia(t *testing.T) {
	h := newBehHarness(t)
	ctx := context.Background()
	h.grade(behUserA, "Prueba", "2026-12-06")
	if _, err := h.settings.SetEvaluationEmailReminders(ctx, behUserA, false); err != nil {
		t.Fatal(err)
	}
	h.at("2026-12-05 09:00")
	h.expectMails("ana@example.com", 0, nil, nil)
	h.at("2026-12-05 12:00")
	if _, err := h.settings.SetEvaluationEmailReminders(ctx, behUserA, true); err != nil {
		t.Fatal(err)
	}
	h.every("2026-12-05 12:05", "2026-12-05 19:55", 5*time.Minute)
	h.expectMails("ana@example.com", 0, nil, nil)
	h.at("2026-12-05 20:00")
	h.expectMails("ana@example.com", 1, []string{"Prueba", "Mañana"}, nil)
	// Desactivada otra vez: nada más (tampoco al día siguiente como "hoy").
	if _, err := h.settings.SetEvaluationEmailReminders(ctx, behUserA, false); err != nil {
		t.Fatal(err)
	}
	h.grade(behUserA, "Otra", "2026-12-07")
	h.every("2026-12-06 09:00", "2026-12-06 21:00", time.Hour)
	h.expectMails("ana@example.com", 1, nil, nil)
}

// 11: correo sin verificar a las 09:00 → skipped sin perder la evaluación;
// verificado a las 15:00 → la extra lo envía. Lo de hoy omitido a las 09:00
// no entra en la extra (solo mañana).
func TestReminderBehavior_VerificacionTardia(t *testing.T) {
	h := newBehHarness(t)
	h.rec.setVerified(behUserA, false)
	h.grade(behUserA, "Para mañana", "2026-12-06")
	h.grade(behUserA, "Para hoy", "2026-12-05")
	h.at("2026-12-05 09:00")
	h.expectMails("ana@example.com", 0, nil, nil)
	var reason string
	if err := h.pool.QueryRow(context.Background(), `SELECT reason FROM academic.evaluation_reminder_deliveries WHERE slot = 'main'`).Scan(&reason); err != nil || reason != "email_unverified" {
		t.Fatalf("main omitida por correo sin verificar: %q %v", reason, err)
	}
	h.at("2026-12-05 15:00")
	h.rec.setVerified(behUserA, true)
	h.at("2026-12-05 20:00")
	h.expectMails("ana@example.com", 1, []string{"Para mañana"}, []string{"Para hoy"})
	var deliveries int
	_ = h.pool.QueryRow(context.Background(), `SELECT count(*) FROM academic.evaluation_reminder_deliveries`).Scan(&deliveries)
	if deliveries != 2 {
		t.Fatalf("historial: main (skipped) + extra (sent), got %d", deliveries)
	}
}

// 14: varias réplicas corriendo las mismas pasadas a la vez → un correo por
// usuario y corrida.
func TestReminderBehavior_ReplicasConcurrentes(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Prueba", "2026-12-06")
	h.grade(behUserB, "Certamen", "2026-12-06")
	workers := []*EvaluationReminderService{h.svc, h.newWorker(), h.newWorker(), h.newWorker()}
	runAll := func(local string) {
		var wg sync.WaitGroup
		for _, w := range workers {
			wg.Add(1)
			go func(w *EvaluationReminderService) {
				defer wg.Done()
				if _, err := w.RunOnce(context.Background(), santiago(t, local)); err != nil {
					t.Error(err)
				}
			}(w)
		}
		wg.Wait()
	}
	runAll("2026-12-05 09:00")
	runAll("2026-12-05 09:05")
	h.grade(behUserA, "Tarde", "2026-12-06")
	runAll("2026-12-05 20:00")
	runAll("2026-12-05 20:05")
	h.expectMails("ana@example.com", 2, []string{"Tarde"}, nil)
	h.expectMails("beto@example.com", 1, nil, nil)
}

// 15: fallo SMTP transitorio → la entrega queda pendiente; un worker nuevo
// (servicio reiniciado) la reintenta tras el backoff y la envía una vez.
func TestReminderBehavior_ReinicioConEntregaPendiente(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Prueba", "2026-12-06")
	h.mailer.fail = func(mail.Message) error { return &mail.SMTPError{Stage: "dial"} }
	if s := h.at("2026-12-05 09:00"); s.Retried != 1 {
		t.Fatalf("primer intento debe quedar en reintento: %+v", s)
	}
	h.mailer.fail = nil
	restarted := h.newWorker()
	h.runWith(restarted, "2026-12-05 09:03") // antes del backoff de 5 min
	h.expectMails("ana@example.com", 0, nil, nil)
	h.runWith(restarted, "2026-12-05 09:05")
	h.expectMails("ana@example.com", 1, []string{"Prueba"}, nil)
	h.every("2026-12-05 09:10", "2026-12-05 21:55", 15*time.Minute)
	h.expectMails("ana@example.com", 1, nil, nil)
}

// Reintentos que alcanzan el corte: desde las 22:00 no se envía; al día
// siguiente la entrega se cierra (window_closed), sus evaluaciones se
// liberan y salen como "hoy" en la main. (Si los 5 intentos se agotan antes
// del corte, la entrega queda failed/max_attempts y también se libera.)
func TestReminderBehavior_ReintentosNoCruzanElCorte(t *testing.T) {
	h := newBehHarness(t)
	h.at("2026-12-05 09:00")
	h.grade(behUserA, "Tarde", "2026-12-06")
	h.mailer.fail = func(mail.Message) error { return &mail.SMTPError{Stage: "dial"} }
	// El servicio vuelve a las 21:40: la extra falla y se reintenta a las
	// 21:45 y 21:55; el siguiente (22:15) ya cae fuera de la ventana.
	h.every("2026-12-05 21:40", "2026-12-05 21:59", time.Minute)
	var status string
	var attempts int
	if err := h.pool.QueryRow(context.Background(), `SELECT status, attempts FROM academic.evaluation_reminder_deliveries WHERE slot = 'extra'`).Scan(&status, &attempts); err != nil || status != "pending" || attempts != 3 {
		t.Fatalf("a las 21:59 la extra sigue pendiente tras 3 intentos: %s %d %v", status, attempts, err)
	}
	h.mailer.fail = nil
	h.every("2026-12-05 22:00", "2026-12-06 08:59", 10*time.Minute)
	h.expectMails("ana@example.com", 0, nil, nil)
	h.at("2026-12-06 09:00")
	h.expectMails("ana@example.com", 1, []string{"Hoy, domingo 6 de diciembre:", "Tarde"}, []string{"Mañana,"})
	var reason string
	if err := h.pool.QueryRow(context.Background(), `SELECT reason FROM academic.evaluation_reminder_deliveries WHERE send_date = '2026-12-05' AND slot = 'extra'`).Scan(&reason); err != nil || reason != "window_closed" {
		t.Fatalf("la extra fallida del 5 se cierra: %q %v", reason, err)
	}
}

// 16, 17 y 18: cambios entre la planificación y el envío (la entrega queda
// pendiente por un fallo SMTP y se revalida al reintentar).
func TestReminderBehavior_CambiosAntesDelEnvio(t *testing.T) {
	for _, tc := range []struct {
		name   string
		change string
	}{
		{"cambio de fecha", `UPDATE academic.grades SET scheduled_date = '2026-12-09' WHERE id = $1`},
		{"eliminada", `DELETE FROM academic.grades WHERE id = $1`},
		{"calificada", `UPDATE academic.grades SET score = 60, status = 'graded' WHERE id = $1`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := newBehHarness(t)
			changed := h.grade(behUserA, "Cambiada", "2026-12-06")
			h.grade(behUserA, "Intacta", "2026-12-06")
			h.mailer.fail = func(mail.Message) error { return &mail.SMTPError{Stage: "dial"} }
			h.at("2026-12-05 09:00")
			h.mailer.fail = nil
			h.exec(tc.change, changed)
			h.at("2026-12-05 09:05")
			h.expectMails("ana@example.com", 1, []string{"Intacta", "mañana tienes 1 evaluación"}, []string{"Cambiada"})
		})
	}
	// Fecha cambiada después de un envío: la nueva fecha se recuerda.
	t.Run("nueva fecha se recuerda", func(t *testing.T) {
		h := newBehHarness(t)
		moved := h.grade(behUserA, "Movida", "2026-12-06")
		h.at("2026-12-05 09:00")
		h.expectMails("ana@example.com", 1, []string{"Movida"}, nil)
		h.exec(`UPDATE academic.grades SET scheduled_date = '2026-12-08' WHERE id = $1`, moved)
		h.at("2026-12-07 09:00")
		h.expectMails("ana@example.com", 2, []string{"Movida", "Mañana, martes 8 de diciembre:"}, nil)
	})
}

// Reglas globales: simulación de dos días con pasadas cada 5 minutos y
// evaluaciones agregadas a toda hora → nunca más de dos correos por usuario
// y día, ninguno fuera de [09:00, 22:00), ninguna evaluación repetida EL
// MISMO DÍA y ninguna en más de tres días distintos (009).
func TestReminderBehavior_NuncaMasDeDosCorreosPorDia(t *testing.T) {
	h := newBehHarness(t)
	type sentAt struct {
		at   time.Time
		text string
	}
	var log []sentAt
	var mu sync.Mutex
	clock := santiago(t, "2026-12-05 00:00")
	h.mailer.fail = func(m mail.Message) error {
		mu.Lock()
		log = append(log, sentAt{clock, m.Text})
		mu.Unlock()
		return nil
	}
	end := santiago(t, "2026-12-07 00:00")
	n := 0
	for ; clock.Before(end); clock = clock.Add(5 * time.Minute) {
		if clock.Minute()%25 == 0 { // una evaluación nueva cada 25 min
			n++
			day := "2026-12-06"
			if clock.Day() == 6 {
				day = "2026-12-07"
			}
			if n%4 == 0 {
				day = clock.In(SantiagoLocation()).Format(isoDate) // para hoy
			}
			h.grade(behUserA, fmt.Sprintf("Eval-%03d", n), day)
		}
		if _, err := h.svc.RunOnce(context.Background(), clock); err != nil {
			t.Fatal(err)
		}
	}
	perDay := map[string]int{}
	seen := map[string]int{} // día + evaluación
	days := map[string]int{} // evaluación -> días en que apareció
	for _, s := range log {
		local := s.at.In(SantiagoLocation())
		if local.Hour() < 9 || local.Hour() >= 22 {
			t.Fatalf("correo fuera de la ventana: %s", local)
		}
		perDay[local.Format(isoDate)]++
		for _, line := range strings.Split(s.text, "\n") {
			if strings.HasPrefix(line, "- ") {
				seen[local.Format(isoDate)+"|"+line]++
				days[line]++
			}
		}
	}
	for day, c := range perDay {
		if c > 2 {
			t.Fatalf("%s: %d correos (máximo 2)", day, c)
		}
	}
	for line, c := range seen {
		if c > 1 {
			t.Fatalf("evaluación repetida %d veces el mismo día: %s", c, line)
		}
	}
	for line, c := range days {
		if c > 3 {
			t.Fatalf("evaluación en %d días (máximo 3): %s", c, line)
		}
	}
	if perDay["2026-12-05"] != 2 || perDay["2026-12-06"] != 2 {
		t.Fatalf("se esperaban 2 correos por día con evaluaciones a toda hora: %v", perDay)
	}
}

// Cambio de horario de septiembre con la BD real: el sábado 5 se avisan la
// del domingo 6 ("mañana") y la del lunes 7 ("pasado mañana"); el domingo 6,
// tras el salto 00:00 → 01:00, la del domingo como "hoy" y la del lunes como
// "mañana", con las fechas correctas.
func TestReminderBehavior_CambioDeHorarioSeptiembre(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Domingo", "2026-09-06")
	h.grade(behUserA, "Lunes", "2026-09-07")
	h.every("2026-09-05 08:00", "2026-09-05 23:55", 5*time.Minute)
	h.expectMails("ana@example.com", 1, []string{"Mañana, domingo 6 de septiembre:", "Domingo", "Pasado mañana, lunes 7 de septiembre:", "Lunes"}, []string{"Hoy"})
	// La noche del cambio (00:00 → 01:00) y la mañana del domingo.
	for at := utcAt(t, "2026-09-06T03:00:00Z"); at.Before(utcAt(t, "2026-09-07T02:00:00Z")); at = at.Add(5 * time.Minute) {
		if _, err := h.svc.RunOnce(context.Background(), at); err != nil {
			t.Fatal(err)
		}
	}
	h.expectMails("ana@example.com", 2, []string{"Hoy, domingo 6 de septiembre:", "Domingo", "Mañana, lunes 7 de septiembre:", "Lunes"}, []string{"Pasado mañana"})
}
