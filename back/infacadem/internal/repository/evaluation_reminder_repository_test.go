package repository

import (
	"context"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

const (
	reminderDay   = "2026-12-05"
	reminderOther = "2026-12-06"
)

// reminderTestPool: schema de prueba + migraciones reales 005 y 006.
func reminderTestPool(t *testing.T) *pgxpool.Pool {
	t.Helper()
	pool := repoTestPool(t)
	exec := func(sql string) error { _, err := pool.Exec(context.Background(), sql); return err }
	applyMigration(t, exec, "005_notification_settings.sql")
	applyMigration(t, exec, "006_evaluation_reminders.sql")
	applyMigration(t, exec, "006_evaluation_reminders.sql") // idempotente
	return pool
}

// seedGrade inserta una evaluación directa en SQL (estado y fecha a medida).
func seedGrade(t *testing.T, pool *pgxpool.Pool, subjectID, name, date, status string, score *int, parentID *string) string {
	t.Helper()
	var id string
	var d any
	if date != "" {
		d = date
	}
	err := pool.QueryRow(context.Background(), `
		INSERT INTO academic.grades (subject_id, parent_grade_id, name, weight, scheduled_date, status, score)
		VALUES ($1, $2, $3, 0.3, $4::date, $5, $6) RETURNING id`,
		subjectID, parentID, name, d, status, score).Scan(&id)
	if err != nil {
		t.Fatalf("seed grade %s: %v", name, err)
	}
	return id
}

func deliveryRows(t *testing.T, pool *pgxpool.Pool) map[string][]string {
	t.Helper()
	rows, err := pool.Query(context.Background(), `
		SELECT d.user_id::text, g.name
		FROM academic.evaluation_reminder_items i
		JOIN academic.evaluation_reminder_deliveries d ON d.id = i.delivery_id
		JOIN academic.grades g ON g.id = i.grade_id
		ORDER BY g.name`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	out := map[string][]string{}
	for rows.Next() {
		var user, name string
		if err := rows.Scan(&user, &name); err != nil {
			t.Fatal(err)
		}
		out[user] = append(out[user], name)
	}
	return out
}

func countDeliveries(t *testing.T, pool *pgxpool.Pool) int {
	t.Helper()
	var n int
	if err := pool.QueryRow(context.Background(), `SELECT count(*) FROM academic.evaluation_reminder_deliveries`).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// Planifica solo evaluaciones pendientes, sin nota, de esa fecha y con la
// preferencia activa; una delivery por usuario; idempotente.
func TestReminderRepo_PlanDay(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	subA := mustSubject(t, pool, repoUserA, mustCurriculum(t, pool, repoUserA, "Malla A"), "Cálculo")
	subB := mustSubject(t, pool, repoUserB, mustCurriculum(t, pool, repoUserB, "Malla B"), "Física")
	score := 55
	parent := seedGrade(t, pool, subA, "Laboratorios", "", "pending", nil, nil)
	seedGrade(t, pool, subA, "A-prueba", reminderDay, "pending", nil, nil)
	seedGrade(t, pool, subA, "A-subnota", reminderDay, "pending", nil, &parent)
	seedGrade(t, pool, subA, "A-con-nota", reminderDay, "graded", &score, nil)
	seedGrade(t, pool, subA, "A-justificada", reminderDay, "excused", nil, nil)
	seedGrade(t, pool, subA, "A-otro-dia", reminderOther, "pending", nil, nil)
	seedGrade(t, pool, subB, "B-prueba", reminderDay, "pending", nil, nil)

	r := NewEvaluationReminderRepository(pool)
	n, err := r.PlanDay(ctx, reminderDay, time.Now())
	if err != nil || n != 3 {
		t.Fatalf("debe planificar 3 evaluaciones: %d %v", n, err)
	}
	got := deliveryRows(t, pool)
	if len(got[repoUserA]) != 2 || got[repoUserA][0] != "A-prueba" || got[repoUserA][1] != "A-subnota" || len(got[repoUserB]) != 1 {
		t.Fatalf("ítems inesperados: %v", got)
	}
	if countDeliveries(t, pool) != 2 {
		t.Fatalf("una delivery por usuario: %d", countDeliveries(t, pool))
	}
	if n, err := r.PlanDay(ctx, reminderDay, time.Now()); err != nil || n != 0 || countDeliveries(t, pool) != 2 {
		t.Fatalf("replanificar no debe duplicar: %d %v", n, err)
	}

	// Evaluación agregada tarde: nuevo resumen solo con ella.
	seedGrade(t, pool, subA, "A-tardia", reminderDay, "pending", nil, nil)
	if n, _ := r.PlanDay(ctx, reminderDay, time.Now()); n != 1 || countDeliveries(t, pool) != 3 {
		t.Fatalf("la evaluación tardía va en un resumen nuevo: %d deliveries=%d", n, countDeliveries(t, pool))
	}

	// Preferencia desactivada: no se planifica.
	if _, err := NewNotificationSettingsRepository(pool).SetEvaluationEmailReminders(ctx, repoUserB, false); err != nil {
		t.Fatal(err)
	}
	seedGrade(t, pool, subB, "B-tardia", reminderDay, "pending", nil, nil)
	if n, _ := r.PlanDay(ctx, reminderDay, time.Now()); n != 0 {
		t.Fatalf("con la preferencia desactivada no se planifica: %d", n)
	}
}

// Recuperación tras caída: una delivery en processing con lease vencido se
// retoma; el worker viejo ya no puede cerrarla (fencing por attempts).
func TestReminderRepo_ClaimLeaseYFencing(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	sub := mustSubject(t, pool, repoUserA, mustCurriculum(t, pool, repoUserA, "Malla"), "Cálculo")
	seedGrade(t, pool, sub, "Prueba", reminderDay, "pending", nil, nil)
	r := NewEvaluationReminderRepository(pool)
	now := time.Now()
	if _, err := r.PlanDay(ctx, reminderDay, now); err != nil {
		t.Fatal(err)
	}
	lease := 5 * time.Minute

	// Lo planificado con `now` se toma en esa misma pasada (sin esperar
	// al siguiente intervalo).
	first, err := r.ClaimNext(ctx, now, lease)
	if err != nil || first == nil || first.Attempts != 1 || first.EvaluationDate != reminderDay || first.UserID != repoUserA {
		t.Fatalf("claim: %+v %v", first, err)
	}
	if again, _ := r.ClaimNext(ctx, now.Add(time.Minute), lease); again != nil {
		t.Fatalf("con lease vigente nadie más la toma: %+v", again)
	}
	// El worker "cae". Vencido el lease, otra pasada la retoma.
	second, err := r.ClaimNext(ctx, now.Add(lease+time.Second), lease)
	if err != nil || second == nil || second.ID != first.ID || second.Attempts != 2 {
		t.Fatalf("debe retomarse con attempts=2: %+v %v", second, err)
	}
	if ok, err := r.Finish(ctx, *first, model.ReminderOutcome{Status: model.ReminderSent}); err != nil || ok {
		t.Fatalf("el worker viejo no puede cerrarla: ok=%v %v", ok, err)
	}
	if ok, err := r.Finish(ctx, *second, model.ReminderOutcome{Status: model.ReminderSent}); err != nil || !ok {
		t.Fatalf("el worker vigente sí: ok=%v %v", ok, err)
	}
	var status string
	var sentAt *time.Time
	if err := pool.QueryRow(ctx, `SELECT status, sent_at FROM academic.evaluation_reminder_deliveries WHERE id = $1`, first.ID).Scan(&status, &sentAt); err != nil || status != "sent" || sentAt == nil {
		t.Fatalf("estado final: %s %v %v", status, sentAt, err)
	}
	if d, _ := r.ClaimNext(ctx, now.Add(time.Hour), lease); d != nil {
		t.Fatalf("una delivery sent no se vuelve a tomar: %+v", d)
	}
}

// Un reintento queda en pending hasta next_attempt_at.
func TestReminderRepo_ReintentoRespetaNextAttempt(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	sub := mustSubject(t, pool, repoUserA, mustCurriculum(t, pool, repoUserA, "Malla"), "Cálculo")
	seedGrade(t, pool, sub, "Prueba", reminderDay, "pending", nil, nil)
	r := NewEvaluationReminderRepository(pool)
	_, _ = r.PlanDay(ctx, reminderDay, time.Now())
	now := time.Now()
	d, _ := r.ClaimNext(ctx, now, time.Minute)
	next := now.Add(10 * time.Minute)
	if ok, err := r.Finish(ctx, *d, model.ReminderOutcome{Status: model.ReminderPending, Reason: model.ReminderReasonRetry, Err: "smtp dial failed", NextAttemptAt: &next}); !ok || err != nil {
		t.Fatalf("finish retry: %v %v", ok, err)
	}
	if got, _ := r.ClaimNext(ctx, now.Add(5*time.Minute), time.Minute); got != nil {
		t.Fatal("antes de next_attempt_at no se reintenta")
	}
	got, err := r.ClaimNext(ctx, now.Add(11*time.Minute), time.Minute)
	if err != nil || got == nil || got.Attempts != 2 {
		t.Fatalf("después sí, con attempts=2: %+v %v", got, err)
	}
}

// Revalidación: fecha cambiada, nota puesta o evaluación eliminada quedan
// fuera del resumen.
func TestReminderRepo_ListValidItemsRevalida(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	sub := mustSubject(t, pool, repoUserA, mustCurriculum(t, pool, repoUserA, "Malla"), "Cálculo")
	parent := seedGrade(t, pool, sub, "Laboratorios", "", "pending", nil, nil)
	keep := seedGrade(t, pool, sub, "Lab 3", reminderDay, "pending", nil, &parent)
	moved := seedGrade(t, pool, sub, "Movida", reminderDay, "pending", nil, nil)
	graded := seedGrade(t, pool, sub, "Con nota", reminderDay, "pending", nil, nil)
	deleted := seedGrade(t, pool, sub, "Borrada", reminderDay, "pending", nil, nil)
	r := NewEvaluationReminderRepository(pool)
	if n, _ := r.PlanDay(ctx, reminderDay, time.Now()); n != 4 {
		t.Fatalf("planificadas: %d", n)
	}
	d, _ := r.ClaimNext(ctx, time.Now(), time.Minute)

	mustExec := func(sql string, args ...any) {
		t.Helper()
		if _, err := pool.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}
	mustExec(`UPDATE academic.grades SET scheduled_date = $2::date WHERE id = $1`, moved, reminderOther)
	mustExec(`UPDATE academic.grades SET score = 60, status = 'graded' WHERE id = $1`, graded)
	mustExec(`DELETE FROM academic.grades WHERE id = $1`, deleted)

	items, err := r.ListValidItems(ctx, d.ID)
	if err != nil || len(items) != 1 || items[0].GradeID != keep {
		t.Fatalf("solo debe quedar Lab 3: %+v %v", items, err)
	}
	if items[0].ParentName == nil || *items[0].ParentName != "Laboratorios" || items[0].SubjectName != "Cálculo" || items[0].Weight != 0.3 {
		t.Fatalf("datos del ítem: %+v", items[0])
	}
	// La evaluación movida se planifica para su nueva fecha.
	if n, _ := r.PlanDay(ctx, reminderOther, time.Now()); n != 1 {
		t.Fatalf("la nueva fecha debe planificarse: %d", n)
	}
}

// Dos réplicas tomando a la vez nunca reciben la misma delivery.
func TestReminderRepo_ClaimConcurrenteSinDuplicados(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	for i, user := range []string{repoUserA, repoUserB, "33333333-3333-4333-8333-333333333333", "44444444-4444-4444-8444-444444444444"} {
		sub := mustSubject(t, pool, user, mustCurriculum(t, pool, user, "Malla"), "Ramo")
		seedGrade(t, pool, sub, "Prueba "+string(rune('A'+i)), reminderDay, "pending", nil, nil)
	}
	r := NewEvaluationReminderRepository(pool)
	// Planificación concurrente: el advisory lock evita resúmenes duplicados.
	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() { defer wg.Done(); _, _ = r.PlanDay(ctx, reminderDay, time.Now()) }()
	}
	wg.Wait()
	if n := countDeliveries(t, pool); n != 4 {
		t.Fatalf("planificar en paralelo no debe duplicar: %d deliveries", n)
	}

	now := time.Now()
	var mu sync.Mutex
	seen := map[string]int{}
	for w := 0; w < 4; w++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for {
				d, err := r.ClaimNext(ctx, now, time.Minute)
				if err != nil || d == nil {
					return
				}
				mu.Lock()
				seen[d.ID]++
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
	if len(seen) != 4 {
		t.Fatalf("deben tomarse las 4: %v", seen)
	}
	for id, n := range seen {
		if n != 1 {
			t.Fatalf("delivery %s tomada %d veces", id, n)
		}
	}
}

// El servicio corre con NewPool (protocolo simple, compatible con poolers):
// el ciclo plan → claim → items → finish debe funcionar igual.
func TestReminderRepo_CicloConPoolDeProduccion(t *testing.T) {
	setup := reminderTestPool(t)
	ctx := context.Background()
	sub := mustSubject(t, setup, repoUserA, mustCurriculum(t, setup, repoUserA, "Malla"), "Cálculo")
	seedGrade(t, setup, sub, "Prueba", reminderDay, "pending", nil, nil)

	pool, err := NewPool(ctx, os.Getenv("ACADEMIC_TEST_DATABASE_URL"))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	r := NewEvaluationReminderRepository(pool)
	if n, err := r.PlanDay(ctx, reminderDay, time.Now()); err != nil || n != 1 {
		t.Fatalf("plan: %d %v", n, err)
	}
	d, err := r.ClaimNext(ctx, time.Now(), time.Minute)
	if err != nil || d == nil {
		t.Fatalf("claim: %+v %v", d, err)
	}
	if items, err := r.ListValidItems(ctx, d.ID); err != nil || len(items) != 1 {
		t.Fatalf("items: %+v %v", items, err)
	}
	next := time.Now().Add(time.Minute)
	if ok, err := r.Finish(ctx, *d, model.ReminderOutcome{Status: model.ReminderPending, Reason: model.ReminderReasonRetry, Err: "x", NextAttemptAt: &next}); !ok || err != nil {
		t.Fatalf("finish retry: %v %v", ok, err)
	}
	d, _ = r.ClaimNext(ctx, next.Add(time.Second), time.Minute)
	if ok, err := r.Finish(ctx, *d, model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonUnverified}); !ok || err != nil {
		t.Fatalf("finish skipped: %v %v", ok, err)
	}
}
