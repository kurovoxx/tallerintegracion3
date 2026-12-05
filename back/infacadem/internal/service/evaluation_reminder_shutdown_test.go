package service

import (
	"context"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/mail"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

// blockingMailer bloquea cada Send hasta recibir un resultado por release y
// avisa por entered cuando un envío empieza.
type blockingMailer struct {
	entered  chan struct{}
	release  chan error
	mu       sync.Mutex
	sent     []mail.Message
	canceled bool // el contexto del envío llegó cancelado
}

func newBlockingMailer() *blockingMailer {
	return &blockingMailer{entered: make(chan struct{}, 10), release: make(chan error, 10)}
}

func (b *blockingMailer) Send(ctx context.Context, msg mail.Message) error {
	b.entered <- struct{}{}
	err := <-b.release
	b.mu.Lock()
	defer b.mu.Unlock()
	if ctx.Err() != nil {
		b.canceled = true
	}
	if err == nil {
		b.sent = append(b.sent, msg)
	}
	return err
}

func (b *blockingMailer) FromDomain() string { return "example.com" }

// lockedStore protege memReminderStore para usarlo desde el worker y el test.
type lockedStore struct {
	mu sync.Mutex
	*memReminderStore
}

func (l *lockedStore) ClaimNext(ctx context.Context, now time.Time, lease time.Duration) (*model.ReminderDelivery, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.memReminderStore.ClaimNext(ctx, now, lease)
}

func (l *lockedStore) Finish(ctx context.Context, d model.ReminderDelivery, out model.ReminderOutcome) (bool, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.memReminderStore.Finish(ctx, d, out)
}

func (l *lockedStore) outcome(id string) (model.ReminderOutcome, bool) {
	l.mu.Lock()
	defer l.mu.Unlock()
	out, ok := l.finished[id]
	return out, ok
}

func (l *lockedStore) pending() int {
	l.mu.Lock()
	defer l.mu.Unlock()
	return len(l.queue)
}

// workerAt: servicio con reloj fijo a las 10:00 de Chile del 4-dic (dentro
// de la ventana) para que el test no dependa de la hora real.
func workerAt(t *testing.T, store EvaluationReminderStore, mailer ReminderMailer) *EvaluationReminderService {
	t.Helper()
	now := santiago(t, "2026-12-04 10:00")
	return NewEvaluationReminderService(store, memSettings{enabled: true}, verified(), mailer,
		EvaluationReminderConfig{Now: func() time.Time { return now }})
}

func waitEntered(t *testing.T, m *blockingMailer) {
	t.Helper()
	select {
	case <-m.entered:
	case <-time.After(5 * time.Second):
		t.Fatal("el worker nunca empezó a enviar")
	}
}

func TestReminderShutdown_WorkerInactivo(t *testing.T) {
	store := &lockedStore{memReminderStore: newMemReminderStore()}
	w := workerAt(t, store, newBlockingMailer()).Start(time.Hour)
	time.Sleep(50 * time.Millisecond) // primera pasada (sin entregas)
	started := time.Now()
	if !w.Stop(time.Second) {
		t.Fatal("un worker inactivo debe detenerse a tiempo")
	}
	if time.Since(started) > 500*time.Millisecond {
		t.Fatalf("detener un worker inactivo tardó %s", time.Since(started))
	}
}

// Apagado durante un envío que termina dentro del plazo: Stop espera, el
// envío no se cancela y la entrega queda sent; la siguiente entrega de la
// cola ya no se toma.
func TestReminderShutdown_EnvioTerminaDentroDelPlazo(t *testing.T) {
	store := &lockedStore{memReminderStore: newMemReminderStore()}
	store.add("d1", "2026-12-04", 0, prueba("Cálculo", "Prueba"))
	store.add("d2", "2026-12-04", 0, prueba("Física", "Control"))
	mailer := newBlockingMailer()
	w := workerAt(t, store, mailer).Start(time.Hour)
	waitEntered(t, mailer)

	stopped := make(chan bool, 1)
	go func() { stopped <- w.Stop(5 * time.Second) }()
	select {
	case <-stopped:
		t.Fatal("Stop no debe volver mientras el envío sigue en curso")
	case <-time.After(150 * time.Millisecond):
	}
	mailer.release <- nil // el servidor acepta
	if ok := <-stopped; !ok {
		t.Fatal("el worker debía detenerse a tiempo")
	}
	if out, ok := store.outcome("d1"); !ok || out.Status != model.ReminderSent {
		t.Fatalf("la entrega en curso debe quedar sent: %+v %v", out, ok)
	}
	if mailer.canceled {
		t.Fatal("el envío en curso no debe recibir un contexto cancelado")
	}
	if _, ok := store.outcome("d2"); ok || store.pending() != 1 {
		t.Fatalf("tras Stop no se toman entregas nuevas (pendientes=%d)", store.pending())
	}
}

// Envío que supera el plazo: Stop vuelve con false sin cerrar la entrega
// (queda en processing para que otro worker la retome).
func TestReminderShutdown_EnvioSuperaElPlazo(t *testing.T) {
	store := &lockedStore{memReminderStore: newMemReminderStore()}
	store.add("d1", "2026-12-04", 0, prueba("Cálculo", "Prueba"))
	mailer := newBlockingMailer()
	w := workerAt(t, store, mailer).Start(time.Hour)
	waitEntered(t, mailer)
	started := time.Now()
	if w.Stop(200 * time.Millisecond) {
		t.Fatal("con el envío bloqueado, Stop debe agotar el plazo")
	}
	if d := time.Since(started); d < 200*time.Millisecond || d > time.Second {
		t.Fatalf("Stop debe respetar el plazo: %s", d)
	}
	if _, ok := store.outcome("d1"); ok {
		t.Fatal("la entrega no debe cerrarse si el plazo se agotó")
	}
	// Limpieza: el envío falla (conexión cortada) y la goroutine termina.
	mailer.release <- errors.New("conexión cerrada")
	if !w.Stop(5 * time.Second) {
		t.Fatal("el worker debe terminar al liberar el envío")
	}
}

func TestReminderShutdown_StopNilYDoble(t *testing.T) {
	var none *ReminderWorker
	if !none.Stop(time.Millisecond) {
		t.Fatal("Stop de un worker inexistente es un no-op")
	}
	w := workerAt(t, &lockedStore{memReminderStore: newMemReminderStore()}, newBlockingMailer()).Start(time.Hour)
	if !w.Stop(time.Second) || !w.Stop(time.Second) {
		t.Fatal("Stop debe ser idempotente")
	}
}

// Recuperación por otro worker (Postgres real): el worker A queda colgado en
// el envío y el apagado se agota; el worker B la retoma al vencer el lease y
// la envía una vez; cuando A por fin falla, ya no puede cerrarla (fencing).
func TestReminderShutdown_RecuperacionPorOtroWorker(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Prueba", "2026-12-06")
	blocked := newBlockingMailer()
	nowA := santiago(t, "2026-12-05 09:00")
	workerA := NewEvaluationReminderService(newReminderRepo(h), h.settings, h.rec, blocked, EvaluationReminderConfig{Now: frozenClock})
	statsA := make(chan RunStats, 1)
	go func() {
		s, err := workerA.RunOnce(context.Background(), nowA)
		if err != nil {
			t.Error(err)
		}
		statsA <- s
	}()
	waitEntered(t, blocked)

	// Vence el lease (5 min): B retoma la entrega y la envía.
	statsB := h.runWith(h.newWorker(), "2026-12-05 09:06")
	if statsB.Sent != 1 {
		t.Fatalf("B debe enviar la entrega retomada: %+v", statsB)
	}
	blocked.release <- errors.New("conexión cerrada") // A muere sin entregar
	if s := <-statsA; s.Lost != 1 || s.Sent != 0 {
		t.Fatalf("A no puede cerrar una entrega retomada: %+v", s)
	}
	h.expectMails("ana@example.com", 1, []string{"Prueba"}, nil)
	var status string
	var attempts int
	if err := h.pool.QueryRow(context.Background(), `SELECT status, attempts FROM academic.evaluation_reminder_deliveries`).Scan(&status, &attempts); err != nil || status != "sent" || attempts != 2 {
		t.Fatalf("estado final: %s attempts=%d %v", status, attempts, err)
	}
}
