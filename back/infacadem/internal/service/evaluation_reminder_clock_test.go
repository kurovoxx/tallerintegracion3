package service

// Reloj del worker (auditoría): el lease, la ventana de envío y los
// reintentos usan la hora real del momento, no la del inicio de la pasada.
// Contra Postgres real (ver evaluation_reminder_behavior_test.go).

import (
	"context"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/identity"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/mail"
)

// fakeClock avanza solo cuando el test lo pide (p. ej. durante un envío).
type fakeClock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *fakeClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.t
}

func (c *fakeClock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.t = c.t.Add(d)
}

// scriptedMailer ejecuta onSend(n, msg) en el envío n (desde 1) y guarda
// los aceptados.
type scriptedMailer struct {
	mu     sync.Mutex
	n      int
	sent   []mail.Message
	onSend func(n int, msg mail.Message) error
}

func (m *scriptedMailer) Send(_ context.Context, msg mail.Message) error {
	m.mu.Lock()
	m.n++
	n := m.n
	m.mu.Unlock()
	var err error
	if m.onSend != nil {
		err = m.onSend(n, msg)
	}
	if err == nil {
		m.mu.Lock()
		m.sent = append(m.sent, msg)
		m.mu.Unlock()
	}
	return err
}

func (m *scriptedMailer) FromDomain() string { return "example.com" }

func (m *scriptedMailer) count() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return len(m.sent)
}

// workerWithClock: réplica sobre la BD del harness con lease de 1 minuto (el
// mínimo configurable, el caso más exigente) y el reloj y mailer dados.
func (h *behHarness) workerWithClock(clock *fakeClock, mailer ReminderMailer) *EvaluationReminderService {
	return NewEvaluationReminderService(newReminderRepo(h), h.settings, h.rec, mailer,
		EvaluationReminderConfig{Lease: time.Minute, Now: clock.Now})
}

func (h *behHarness) deliveryState(email string) (status string, attempts int, nextAttempt time.Time) {
	h.t.Helper()
	err := h.pool.QueryRow(context.Background(), `
		SELECT d.status, d.attempts, d.next_attempt_at
		FROM academic.evaluation_reminder_deliveries d
		WHERE d.user_id = (SELECT CASE $1 WHEN 'ana' THEN $2::uuid ELSE $3::uuid END)
		ORDER BY d.created_at DESC LIMIT 1`, email, behUserA, behUserB).Scan(&status, &attempts, &nextAttempt)
	if err != nil {
		h.t.Fatal(err)
	}
	return status, attempts, nextAttempt
}

// La pasada de A dura más que el lease (1 min): A envía a Ana (50 s) y toma
// la entrega de Beto recién entonces. Mientras A envía a Beto, B corre su
// pasada 70 s después del inicio de la de A. El lease de Beto se cuenta
// desde el claim real de A, así que B no puede retomarla: un solo correo.
// (Con el reloj del inicio de la pasada, el lease de Beto habría vencido a
// los 60 s y B lo habría enviado de nuevo.)
func TestReminderClock_LeaseSeCuentaDesdeElClaimReal(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Prueba Ana", "2026-12-06")
	h.grade(behUserB, "Prueba Beto", "2026-12-06")
	start := santiago(t, "2026-12-05 09:00")
	clock := &fakeClock{t: start}
	mailerB := &scriptedMailer{}
	workerB := h.workerWithClock(&fakeClock{t: start.Add(70 * time.Second)}, mailerB)
	var statsB RunStats
	mailerA := &scriptedMailer{onSend: func(n int, _ mail.Message) error {
		clock.Advance(50 * time.Second) // cada envío de A tarda 50 s
		if n == 2 {
			// Durante el envío de A a Beto (A tomó la entrega en T+50 s),
			// B corre su pasada en T+70 s.
			var err error
			statsB, err = workerB.RunOnce(context.Background(), start.Add(70*time.Second))
			if err != nil {
				t.Error(err)
			}
		}
		return nil
	}}
	statsA, err := h.workerWithClock(clock, mailerA).RunOnce(context.Background(), start)
	if err != nil {
		t.Fatal(err)
	}
	if statsA.Sent != 2 || statsA.Lost != 0 {
		t.Fatalf("A debe enviar y cerrar ambas: %+v", statsA)
	}
	if statsB.Sent != 0 || mailerB.count() != 0 {
		t.Fatalf("B no puede retomar una entrega con lease vigente: %+v", statsB)
	}
	if mailerA.count() != 2 {
		t.Fatalf("un correo por usuario: %d", mailerA.count())
	}
	if status, attempts, _ := h.deliveryState("beto"); status != "sent" || attempts != 1 {
		t.Fatalf("Beto: %s attempts=%d", status, attempts)
	}
}

// Cuando el lease vence de verdad (el worker murió), otra réplica sí la
// retoma; el worker viejo ya no puede cerrarla (fencing por attempts).
func TestReminderClock_RecuperacionTrasVencerElLease(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Prueba", "2026-12-06")
	start := santiago(t, "2026-12-05 09:00")
	clockA := &fakeClock{t: start}
	release := make(chan struct{})
	entered := make(chan struct{})
	mailerA := &scriptedMailer{onSend: func(int, mail.Message) error {
		close(entered)
		<-release
		return &mail.SMTPError{Stage: "dial"} // la conexión de A murió
	}}
	statsA := make(chan RunStats, 1)
	go func() {
		s, err := h.workerWithClock(clockA, mailerA).RunOnce(context.Background(), start)
		if err != nil {
			t.Error(err)
		}
		statsA <- s
	}()
	<-entered
	mailerB := &scriptedMailer{}
	at := start.Add(59 * time.Second)
	if _, err := h.workerWithClock(&fakeClock{t: at}, mailerB).RunOnce(context.Background(), at); err != nil {
		t.Fatal(err)
	}
	if mailerB.count() != 0 {
		t.Fatal("a los 59 s el lease de 1 min sigue vigente")
	}
	late := start.Add(61 * time.Second)
	sB, err := h.workerWithClock(&fakeClock{t: late}, mailerB).RunOnce(context.Background(), late)
	if err != nil || sB.Sent != 1 {
		t.Fatalf("a los 61 s otra réplica la retoma: %+v %v", sB, err)
	}
	close(release)
	if s := <-statsA; s.Lost != 1 || s.Sent != 0 {
		t.Fatalf("A no puede cerrar una entrega retomada: %+v", s)
	}
	if status, attempts, _ := h.deliveryState("ana"); status != "sent" || attempts != 2 {
		t.Fatalf("estado final: %s attempts=%d", status, attempts)
	}
}

// Varias réplicas corriendo a la vez con pasadas largas: cada entrega se
// envía una sola vez.
func TestReminderClock_ReplicasConPasadasLargas(t *testing.T) {
	h := newBehHarness(t)
	users := []string{behUserA, behUserB}
	for _, u := range users {
		h.grade(u, "Prueba", "2026-12-06")
	}
	start := santiago(t, "2026-12-05 09:00")
	var mu sync.Mutex
	perRecipient := map[string]int{}
	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		clock := &fakeClock{t: start}
		m := &scriptedMailer{onSend: func(_ int, msg mail.Message) error {
			clock.Advance(40 * time.Second)
			mu.Lock()
			perRecipient[msg.To]++
			mu.Unlock()
			return nil
		}}
		w := h.workerWithClock(clock, m)
		wg.Add(1)
		go func() {
			defer wg.Done()
			if _, err := w.RunOnce(context.Background(), start); err != nil {
				t.Error(err)
			}
		}()
	}
	wg.Wait()
	if perRecipient["ana@example.com"] != 1 || perRecipient["beto@example.com"] != 1 {
		t.Fatalf("un envío por destinatario: %v", perRecipient)
	}
}

// Un envío que termina después de las 22:00 no deja que la pasada tome
// otra entrega: la siguiente queda pendiente y al día siguiente se cierra
// (window_closed) y sale como "hoy".
func TestReminderClock_NoTomaEntregasDespuesDelCorte(t *testing.T) {
	h := newBehHarness(t)
	h.at("2026-12-05 09:00")
	h.at("2026-12-05 20:00")
	h.exec(`DELETE FROM academic.evaluation_reminder_runs WHERE slot = 'extra'`) // rehacer la extra a las 21:59
	h.grade(behUserA, "Tarde Ana", "2026-12-06")
	h.grade(behUserB, "Tarde Beto", "2026-12-06")
	start := santiago(t, "2026-12-05 21:59").Add(30 * time.Second)
	clock := &fakeClock{t: start}
	m := &scriptedMailer{onSend: func(int, mail.Message) error {
		clock.Advance(40 * time.Second) // termina a las 22:00:10
		return nil
	}}
	stats, err := h.workerWithClock(clock, m).RunOnce(context.Background(), start)
	if err != nil {
		t.Fatal(err)
	}
	if stats.Sent != 1 || m.count() != 1 {
		t.Fatalf("solo el envío que empezó antes de las 22:00: %+v", stats)
	}
	var pending int
	_ = h.pool.QueryRow(context.Background(), `SELECT count(*) FROM academic.evaluation_reminder_deliveries WHERE status = 'pending'`).Scan(&pending)
	if pending != 1 {
		t.Fatalf("la otra entrega queda pendiente sin tomarse: %d", pending)
	}
	h.at("2026-12-06 09:00")
	// La pendiente (la que no se tomó) sale al día siguiente como hoy. La
	// ya enviada también vuelve como hoy: otro día de envío (009).
	got := map[string]int{}
	for _, addr := range []string{"ana@example.com", "beto@example.com"} {
		for _, msg := range h.mails(addr) {
			if strings.Contains(msg.Text, "Hoy, domingo 6 de diciembre:") && strings.Contains(msg.Text, "Tarde") {
				got[addr]++
			}
		}
	}
	if got["ana@example.com"] != 1 || got["beto@example.com"] != 1 {
		t.Fatalf("la pendiente y la ya enviada salen una vez como hoy: %v", got)
	}
}

// Si la consulta a Auth hace cruzar las 22:00, el envío no se inicia: la
// entrega queda skipped/window_closed y sus evaluaciones se liberan.
func TestReminderClock_NoIniciaSMTPDespuesDelCorte(t *testing.T) {
	h := newBehHarness(t)
	h.at("2026-12-05 09:00")
	h.at("2026-12-05 20:00")
	h.exec(`DELETE FROM academic.evaluation_reminder_runs WHERE slot = 'extra'`)
	h.grade(behUserA, "Tarde", "2026-12-06")
	start := santiago(t, "2026-12-05 21:59").Add(50 * time.Second)
	clock := &fakeClock{t: start}
	slowAuth := &advancingRecipients{inner: h.rec, clock: clock, by: 15 * time.Second}
	m := &scriptedMailer{}
	w := NewEvaluationReminderService(newReminderRepo(h), h.settings, slowAuth, m,
		EvaluationReminderConfig{Lease: time.Minute, Now: clock.Now})
	stats, err := w.RunOnce(context.Background(), start)
	if err != nil {
		t.Fatal(err)
	}
	if m.count() != 0 || stats.Skipped != 1 {
		t.Fatalf("no debe iniciarse SMTP a las 22:00:05: %+v enviados=%d", stats, m.count())
	}
	var reason string
	var active bool
	if err := h.pool.QueryRow(context.Background(), `
		SELECT d.reason, i.active FROM academic.evaluation_reminder_deliveries d
		JOIN academic.evaluation_reminder_items i ON i.delivery_id = d.id
		WHERE d.slot = 'extra'`).Scan(&reason, &active); err != nil || reason != "window_closed" || active {
		t.Fatalf("skipped/window_closed y liberada: %q active=%v %v", reason, active, err)
	}
}

// El reintento se calcula desde la hora real del fallo, no desde el inicio
// de la pasada.
func TestReminderClock_ReintentoConHoraActual(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Prueba", "2026-12-06")
	start := santiago(t, "2026-12-05 09:00")
	clock := &fakeClock{t: start}
	m := &scriptedMailer{onSend: func(int, mail.Message) error {
		clock.Advance(40 * time.Second)
		return &mail.SMTPError{Stage: "dial"}
	}}
	if _, err := h.workerWithClock(clock, m).RunOnce(context.Background(), start); err != nil {
		t.Fatal(err)
	}
	status, _, next := h.deliveryState("ana")
	want := start.Add(40*time.Second + 5*time.Minute)
	if status != "pending" || !next.Equal(want) {
		t.Fatalf("reintento: %s next=%s, want %s", status, next.UTC(), want.UTC())
	}
}

// advancingRecipients simula una consulta lenta a Auth.
type advancingRecipients struct {
	inner ReminderRecipients
	clock *fakeClock
	by    time.Duration
}

func (a *advancingRecipients) LookupRecipients(ctx context.Context, ids []string) (map[string]identity.Recipient, error) {
	a.clock.Advance(a.by)
	return a.inner.LookupRecipients(ctx, ids)
}
