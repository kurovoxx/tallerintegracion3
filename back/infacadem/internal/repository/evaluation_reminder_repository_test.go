package repository

import (
	"context"
	"os"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

const (
	sendDay  = "2026-12-05" // día de envío (hoy)
	nextDay  = "2026-12-06" // mañana
	laterDay = "2026-12-07"
	// Pasado mañana del día de envío (ventana de tres días, migración 009).
	dayAfterDay = laterDay
	// Primera fecha fuera de la ventana (hoy + 3).
	outOfWindowDay = "2026-12-08"
	userC          = "33333333-3333-4333-8333-333333333333"
	userD          = "44444444-4444-4444-8444-444444444444"
)

var t0 = time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC) // 09:00 en Chile

// reminderTestPool: schema de prueba + migraciones reales 006 a 009.
func reminderTestPool(t *testing.T) *pgxpool.Pool {
	t.Helper()
	pool := repoTestPool(t)
	exec := func(sql string) error { _, err := pool.Exec(context.Background(), sql); return err }
	for _, m := range []string{"006_notification_settings.sql", "007_evaluation_reminders.sql", "008_evaluation_reminder_batches.sql", "009_evaluation_reminder_three_days.sql"} {
		applyMigration(t, exec, m)
	}
	applyMigration(t, exec, "008_evaluation_reminder_batches.sql")    // idempotente
	applyMigration(t, exec, "009_evaluation_reminder_three_days.sql") // idempotente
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

func subjectFor(t *testing.T, pool *pgxpool.Pool, user, name string) string {
	t.Helper()
	return mustSubject(t, pool, user, mustCurriculum(t, pool, user, "Malla "+name), name)
}

// itemsByUser: "user|slot" -> ["nombre:kind:active", ...] ordenado.
func itemsByUser(t *testing.T, pool *pgxpool.Pool) map[string][]string {
	t.Helper()
	rows, err := pool.Query(context.Background(), `
		SELECT d.user_id::text || '|' || COALESCE(d.slot, ''), g.name || ':' || i.kind || ':' || i.active::text
		FROM academic.evaluation_reminder_items i
		JOIN academic.evaluation_reminder_deliveries d ON d.id = i.delivery_id
		JOIN academic.grades g ON g.id = i.grade_id`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	out := map[string][]string{}
	for rows.Next() {
		var k, v string
		if err := rows.Scan(&k, &v); err != nil {
			t.Fatal(err)
		}
		out[k] = append(out[k], v)
	}
	for k := range out {
		sort.Strings(out[k])
	}
	return out
}

func countRows(t *testing.T, pool *pgxpool.Pool, sql string, args ...any) int {
	t.Helper()
	var n int
	if err := pool.QueryRow(context.Background(), sql, args...).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

func mustPlan(t *testing.T, r *EvaluationReminderRepository, slot string, now time.Time) model.ReminderPlan {
	t.Helper()
	p, err := r.PlanRun(context.Background(), sendDay, nextDay, dayAfterDay, slot, now)
	if err != nil {
		t.Fatalf("plan %s: %v", slot, err)
	}
	return p
}

// main: evaluaciones de hoy (today) y mañana (tomorrow), solo pendientes y
// sin nota, con la preferencia activa, una entrega por usuario; la corrida
// se ejecuta una sola vez.
func TestReminderRepo_PlanRunMain(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	subA := subjectFor(t, pool, repoUserA, "Cálculo")
	subB := subjectFor(t, pool, repoUserB, "Física")
	subC := subjectFor(t, pool, userC, "Historia")
	score := 55
	parent := seedGrade(t, pool, subA, "Laboratorios", "", "pending", nil, nil)
	seedGrade(t, pool, subA, "A-hoy", sendDay, "pending", nil, nil)
	seedGrade(t, pool, subA, "A-manana", nextDay, "pending", nil, nil)
	seedGrade(t, pool, subA, "A-subnota", nextDay, "pending", nil, &parent)
	seedGrade(t, pool, subA, "A-con-nota", nextDay, "graded", &score, nil)
	seedGrade(t, pool, subA, "A-justificada", nextDay, "excused", nil, nil)
	seedGrade(t, pool, subA, "A-pasado-manana", dayAfterDay, "pending", nil, nil)
	seedGrade(t, pool, subA, "A-en-tres-dias", outOfWindowDay, "pending", nil, nil) // fuera de la ventana
	seedGrade(t, pool, subA, "A-ayer", "2026-12-04", "pending", nil, nil)
	seedGrade(t, pool, subB, "B-manana", nextDay, "pending", nil, nil)
	seedGrade(t, pool, subC, "C-manana", nextDay, "pending", nil, nil)
	if _, err := NewNotificationSettingsRepository(pool).SetEvaluationEmailReminders(ctx, userC, false); err != nil {
		t.Fatal(err)
	}

	r := NewEvaluationReminderRepository(pool)
	p := mustPlan(t, r, model.ReminderSlotMain, t0)
	// Ventana de tres días (009): hoy, mañana y pasado mañana; hoy+3,
	// vencidas, con nota, no pendientes y preferencia apagada quedan fuera.
	if !p.Created || p.Planned != 5 {
		t.Fatalf("main: %+v", p)
	}
	got := itemsByUser(t, pool)
	if strings.Join(got[repoUserA+"|main"], ",") != "A-hoy:today:true,A-manana:tomorrow:true,A-pasado-manana:day_after:true,A-subnota:tomorrow:true" ||
		strings.Join(got[repoUserB+"|main"], ",") != "B-manana:tomorrow:true" || len(got) != 2 {
		t.Fatalf("ítems inesperados: %v", got)
	}
	if n := countRows(t, pool, `SELECT count(*) FROM academic.evaluation_reminder_deliveries WHERE send_date = $1::date AND slot = 'main' AND next_attempt_at = $2::timestamptz`, sendDay, t0); n != 2 {
		t.Fatalf("una entrega por usuario, lista para esta pasada: %d", n)
	}
	// La corrida ya se ejecutó: no vuelve a planificar aunque haya nuevas.
	seedGrade(t, pool, subA, "A-tardia", nextDay, "pending", nil, nil)
	if p := mustPlan(t, r, model.ReminderSlotMain, t0.Add(time.Hour)); p.Created || p.Planned != 0 {
		t.Fatalf("main repetida: %+v", p)
	}
	if n := countRows(t, pool, `SELECT count(*) FROM academic.evaluation_reminder_runs`); n != 1 {
		t.Fatalf("corridas registradas: %d", n)
	}
}

// extra: solo evaluaciones de mañana aún sin ítem activo (las de la main no
// se repiten, las de hoy no entran) y una sola vez.
func TestReminderRepo_PlanRunExtra(t *testing.T) {
	pool := reminderTestPool(t)
	sub := subjectFor(t, pool, repoUserA, "Cálculo")
	seedGrade(t, pool, sub, "En-main", nextDay, "pending", nil, nil)
	r := NewEvaluationReminderRepository(pool)
	mustPlan(t, r, model.ReminderSlotMain, t0)
	seedGrade(t, pool, sub, "Tardia-1", nextDay, "pending", nil, nil)
	seedGrade(t, pool, sub, "Tardia-2", nextDay, "pending", nil, nil)
	seedGrade(t, pool, sub, "Hoy-tardia", sendDay, "pending", nil, nil)

	p := mustPlan(t, r, model.ReminderSlotExtra, t0.Add(11*time.Hour))
	if !p.Created || p.Planned != 2 {
		t.Fatalf("extra: %+v", p)
	}
	got := itemsByUser(t, pool)
	if strings.Join(got[repoUserA+"|extra"], ",") != "Tardia-1:tomorrow:true,Tardia-2:tomorrow:true" {
		t.Fatalf("extra con solo las tardías de mañana: %v", got)
	}
	seedGrade(t, pool, sub, "Tardia-3", nextDay, "pending", nil, nil)
	if p := mustPlan(t, r, model.ReminderSlotExtra, t0.Add(12*time.Hour)); p.Created || p.Planned != 0 {
		t.Fatalf("la extra se ejecuta una sola vez: %+v", p)
	}
	// La base impide dos entregas vigentes del mismo usuario en la misma corrida.
	if _, err := pool.Exec(context.Background(), `
		INSERT INTO academic.evaluation_reminder_deliveries (user_id, send_date, slot)
		VALUES ($1, $2::date, 'extra')`, repoUserA, sendDay); err == nil {
		t.Fatal("ux_evaluation_reminder_deliveries_slot debe impedir otra extra vigente")
	}
}

// Finish ajusta ítems: sent conserva solo los notificados; skipped y failed
// liberan todo (sin borrar filas) y la evaluación puede volver a planificarse;
// un reintento los mantiene reservados.
func TestReminderRepo_FinishLiberaItems(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	subA := subjectFor(t, pool, repoUserA, "Cálculo")
	subB := subjectFor(t, pool, repoUserB, "Física")
	a1 := seedGrade(t, pool, subA, "A1", nextDay, "pending", nil, nil)
	seedGrade(t, pool, subA, "A2", nextDay, "pending", nil, nil)
	seedGrade(t, pool, subB, "B1", nextDay, "pending", nil, nil)
	r := NewEvaluationReminderRepository(pool)
	mustPlan(t, r, model.ReminderSlotMain, t0)

	claims := map[string]*model.ReminderDelivery{}
	for {
		d, err := r.ClaimNext(ctx, t0, time.Minute)
		if err != nil {
			t.Fatal(err)
		}
		if d == nil {
			break
		}
		if d.SendDate != sendDay || d.Slot != model.ReminderSlotMain {
			t.Fatalf("delivery: %+v", d)
		}
		claims[d.UserID] = d
	}
	// A: enviada solo con A1 (A2 quedó fuera al revalidar).
	if ok, err := r.Finish(ctx, *claims[repoUserA], model.ReminderOutcome{Status: model.ReminderSent, NotifiedGradeIDs: []string{a1}}); !ok || err != nil {
		t.Fatalf("finish sent: %v %v", ok, err)
	}
	// B: correo sin verificar.
	if ok, err := r.Finish(ctx, *claims[repoUserB], model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonUnverified}); !ok || err != nil {
		t.Fatalf("finish skipped: %v %v", ok, err)
	}
	got := itemsByUser(t, pool)
	if strings.Join(got[repoUserA+"|main"], ",") != "A1:tomorrow:true,A2:tomorrow:false" ||
		strings.Join(got[repoUserB+"|main"], ",") != "B1:tomorrow:false" {
		t.Fatalf("ítems tras cerrar: %v", got)
	}
	// La extra vuelve a considerar lo liberado (A2 y B1), nunca A1.
	if p := mustPlan(t, r, model.ReminderSlotExtra, t0.Add(11*time.Hour)); p.Planned != 2 {
		t.Fatalf("extra con lo liberado: %+v", p)
	}
	got = itemsByUser(t, pool)
	if strings.Join(got[repoUserA+"|extra"], ",") != "A2:tomorrow:true" || strings.Join(got[repoUserB+"|extra"], ",") != "B1:tomorrow:true" {
		t.Fatalf("extra: %v", got)
	}
	// El historial se conserva: 4 entregas, ninguna borrada.
	if n := countRows(t, pool, `SELECT count(*) FROM academic.evaluation_reminder_deliveries`); n != 4 {
		t.Fatalf("entregas: %d", n)
	}
	// La base impide un segundo ítem activo de la misma evaluación y fecha.
	if _, err := pool.Exec(ctx, `
		INSERT INTO academic.evaluation_reminder_items (delivery_id, grade_id, scheduled_date, kind)
		SELECT id, $1, $2::date, 'tomorrow' FROM academic.evaluation_reminder_deliveries
		WHERE user_id = $3 AND slot = 'extra'`, a1, nextDay, repoUserA); err == nil {
		t.Fatal("ux_evaluation_reminder_items_active debe impedir repetir A1")
	}
}

// Reintento: la entrega vuelve a pending con sus ítems reservados y solo se
// toma después de next_attempt_at.
func TestReminderRepo_ReintentoRespetaNextAttempt(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	sub := subjectFor(t, pool, repoUserA, "Cálculo")
	seedGrade(t, pool, sub, "Prueba", nextDay, "pending", nil, nil)
	r := NewEvaluationReminderRepository(pool)
	mustPlan(t, r, model.ReminderSlotMain, t0)
	d, _ := r.ClaimNext(ctx, t0, time.Minute)
	next := t0.Add(10 * time.Minute)
	if ok, err := r.Finish(ctx, *d, model.ReminderOutcome{Status: model.ReminderPending, Reason: model.ReminderReasonRetry, Err: "smtp dial failed", NextAttemptAt: &next}); !ok || err != nil {
		t.Fatalf("finish retry: %v %v", ok, err)
	}
	if got := itemsByUser(t, pool); strings.Join(got[repoUserA+"|main"], ",") != "Prueba:tomorrow:true" {
		t.Fatalf("un reintento mantiene la reserva: %v", got)
	}
	if got, _ := r.ClaimNext(ctx, t0.Add(5*time.Minute), time.Minute); got != nil {
		t.Fatal("antes de next_attempt_at no se reintenta")
	}
	got, err := r.ClaimNext(ctx, t0.Add(11*time.Minute), time.Minute)
	if err != nil || got == nil || got.Attempts != 2 {
		t.Fatalf("después sí, con attempts=2: %+v %v", got, err)
	}
}

// Recuperación tras caída: una delivery en processing con lease vencido se
// retoma; el worker viejo ya no puede cerrarla (fencing por attempts).
func TestReminderRepo_ClaimLeaseYFencing(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	sub := subjectFor(t, pool, repoUserA, "Cálculo")
	seedGrade(t, pool, sub, "Prueba", nextDay, "pending", nil, nil)
	r := NewEvaluationReminderRepository(pool)
	mustPlan(t, r, model.ReminderSlotMain, t0)
	lease := 5 * time.Minute

	// Lo planificado con `now` se toma en esa misma pasada.
	first, err := r.ClaimNext(ctx, t0, lease)
	if err != nil || first == nil || first.Attempts != 1 || first.SendDate != sendDay || first.UserID != repoUserA {
		t.Fatalf("claim: %+v %v", first, err)
	}
	if again, _ := r.ClaimNext(ctx, t0.Add(time.Minute), lease); again != nil {
		t.Fatalf("con lease vigente nadie más la toma: %+v", again)
	}
	second, err := r.ClaimNext(ctx, t0.Add(lease+time.Second), lease)
	if err != nil || second == nil || second.ID != first.ID || second.Attempts != 2 {
		t.Fatalf("debe retomarse con attempts=2: %+v %v", second, err)
	}
	if ok, err := r.Finish(ctx, *first, model.ReminderOutcome{Status: model.ReminderSkipped, Reason: model.ReminderReasonDisabled}); err != nil || ok {
		t.Fatalf("el worker viejo no puede cerrarla: ok=%v %v", ok, err)
	}
	if got := itemsByUser(t, pool); strings.Join(got[repoUserA+"|main"], ",") != "Prueba:tomorrow:true" {
		t.Fatalf("un cierre rechazado no toca los ítems: %v", got)
	}
	if ok, err := r.Finish(ctx, *second, model.ReminderOutcome{Status: model.ReminderSent, NotifiedGradeIDs: []string{}}); err != nil || !ok {
		t.Fatalf("el worker vigente sí: ok=%v %v", ok, err)
	}
	if d, _ := r.ClaimNext(ctx, t0.Add(time.Hour), lease); d != nil {
		t.Fatalf("una delivery sent no se vuelve a tomar: %+v", d)
	}
}

// CloseStale: entregas de días anteriores pendientes (o en curso con lease
// vencido) pasan a skipped/window_closed y liberan sus ítems; una en curso
// con lease vigente se deja a su worker.
func TestReminderRepo_CloseStale(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	subA := subjectFor(t, pool, repoUserA, "Cálculo")
	subB := subjectFor(t, pool, repoUserB, "Física")
	seedGrade(t, pool, subA, "A", nextDay, "pending", nil, nil)
	seedGrade(t, pool, subB, "B", nextDay, "pending", nil, nil)
	r := NewEvaluationReminderRepository(pool)
	mustPlan(t, r, model.ReminderSlotMain, t0)
	// B queda en processing con lease largo (worker vivo).
	if _, err := pool.Exec(ctx, `
		UPDATE academic.evaluation_reminder_deliveries
		SET status = 'processing', attempts = 1, locked_until = $2::timestamptz
		WHERE user_id = $1`, repoUserB, t0.Add(48*time.Hour)); err != nil {
		t.Fatal(err)
	}
	if n, err := r.CloseStale(ctx, sendDay, t0); err != nil || n != 0 {
		t.Fatalf("las del mismo día no se cierran: %d %v", n, err)
	}
	n, err := r.CloseStale(ctx, nextDay, t0.Add(24*time.Hour))
	if err != nil || n != 1 {
		t.Fatalf("debe cerrar solo la pendiente de ayer: %d %v", n, err)
	}
	got := itemsByUser(t, pool)
	if strings.Join(got[repoUserA+"|main"], ",") != "A:tomorrow:false" || strings.Join(got[repoUserB+"|main"], ",") != "B:tomorrow:true" {
		t.Fatalf("ítems tras cerrar: %v", got)
	}
	if n := countRows(t, pool, `SELECT count(*) FROM academic.evaluation_reminder_deliveries WHERE status = 'skipped' AND reason = 'window_closed'`); n != 1 {
		t.Fatalf("motivo: %d", n)
	}
}

// Revalidación: fecha cambiada, nota puesta o evaluación eliminada quedan
// fuera del resumen.
func TestReminderRepo_ListValidItemsRevalida(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	sub := subjectFor(t, pool, repoUserA, "Cálculo")
	parent := seedGrade(t, pool, sub, "Laboratorios", "", "pending", nil, nil)
	keep := seedGrade(t, pool, sub, "Lab 3", nextDay, "pending", nil, &parent)
	today := seedGrade(t, pool, sub, "Quiz de hoy", sendDay, "pending", nil, nil)
	moved := seedGrade(t, pool, sub, "Movida", nextDay, "pending", nil, nil)
	graded := seedGrade(t, pool, sub, "Con nota", nextDay, "pending", nil, nil)
	deleted := seedGrade(t, pool, sub, "Borrada", nextDay, "pending", nil, nil)
	r := NewEvaluationReminderRepository(pool)
	if p := mustPlan(t, r, model.ReminderSlotMain, t0); p.Planned != 5 {
		t.Fatalf("planificadas: %+v", p)
	}
	d, _ := r.ClaimNext(ctx, t0, time.Minute)
	for _, q := range []struct {
		sql  string
		args []any
	}{
		{`UPDATE academic.grades SET scheduled_date = $2::date WHERE id = $1`, []any{moved, laterDay}},
		{`UPDATE academic.grades SET score = 60, status = 'graded' WHERE id = $1`, []any{graded}},
		{`DELETE FROM academic.grades WHERE id = $1`, []any{deleted}},
	} {
		if _, err := pool.Exec(ctx, q.sql, q.args...); err != nil {
			t.Fatal(err)
		}
	}
	items, err := r.ListValidItems(ctx, d.ID)
	if err != nil || len(items) != 2 || items[0].GradeID != today || items[1].GradeID != keep {
		t.Fatalf("deben quedar el quiz de hoy y Lab 3: %+v %v", items, err)
	}
	if items[0].Kind != model.ReminderKindToday || items[0].ScheduledDate != sendDay ||
		items[1].Kind != model.ReminderKindTomorrow || items[1].ScheduledDate != nextDay ||
		items[1].ParentName == nil || *items[1].ParentName != "Laboratorios" || items[1].Weight != 0.3 {
		t.Fatalf("datos de los ítems: %+v", items)
	}
	if ok, err := r.Finish(ctx, *d, model.ReminderOutcome{Status: model.ReminderSent, NotifiedGradeIDs: []string{today, keep}}); !ok || err != nil {
		t.Fatalf("finish: %v %v", ok, err)
	}
	// La movida se libera y puede planificarse para su nueva fecha.
	if n := countRows(t, pool, `SELECT count(*) FROM academic.evaluation_reminder_items WHERE grade_id = $1 AND active`, moved); n != 0 {
		t.Fatalf("la evaluación movida debe quedar liberada")
	}
	// Al día siguiente (06/12): la movida (ahora mañana) y Lab 3, que ya se
	// avisó ayer pero hoy es otro día de envío (deduplicación diaria, 009).
	if p, err := r.PlanRun(ctx, nextDay, laterDay, "2026-12-08", model.ReminderSlotMain, t0.Add(24*time.Hour)); err != nil || p.Planned != 2 {
		t.Fatalf("la nueva fecha y Lab 3 deben planificarse: %+v %v", p, err)
	}
	if n := countRows(t, pool, `SELECT count(*) FROM academic.evaluation_reminder_items WHERE active AND send_date = $1::date AND grade_id IN ($2, $3)`, nextDay, moved, keep); n != 2 {
		t.Fatalf("ítems del 06/12: %d", n)
	}
}

// Dos o más réplicas a la vez: la corrida se ejecuta una sola vez y cada
// entrega la toma una sola réplica.
func TestReminderRepo_ConcurrenciaEntreReplicas(t *testing.T) {
	pool := reminderTestPool(t)
	ctx := context.Background()
	for i, user := range []string{repoUserA, repoUserB, userC, userD} {
		sub := subjectFor(t, pool, user, "Ramo")
		seedGrade(t, pool, sub, "Prueba "+string(rune('A'+i)), nextDay, "pending", nil, nil)
	}
	r := NewEvaluationReminderRepository(pool)
	var wg sync.WaitGroup
	var mu sync.Mutex
	created := 0
	for i := 0; i < 6; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			p, err := r.PlanRun(ctx, sendDay, nextDay, dayAfterDay, model.ReminderSlotMain, t0)
			if err != nil {
				t.Error(err)
				return
			}
			if p.Created {
				mu.Lock()
				created++
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
	if created != 1 || countRows(t, pool, `SELECT count(*) FROM academic.evaluation_reminder_deliveries`) != 4 {
		t.Fatalf("la corrida debe ejecutarse una vez: created=%d", created)
	}
	seen := map[string]int{}
	for w := 0; w < 4; w++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for {
				d, err := r.ClaimNext(ctx, t0, time.Minute)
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
// el ciclo completo, incluidos los arrays uuid[] de Finish y CloseStale,
// debe funcionar igual.
func TestReminderRepo_CicloConPoolDeProduccion(t *testing.T) {
	setup := reminderTestPool(t)
	ctx := context.Background()
	sub := subjectFor(t, setup, repoUserA, "Cálculo")
	g1 := seedGrade(t, setup, sub, "Prueba", nextDay, "pending", nil, nil)
	seedGrade(t, setup, sub, "Otra", nextDay, "pending", nil, nil)

	pool, err := NewPool(ctx, os.Getenv("ACADEMIC_TEST_DATABASE_URL"))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	r := NewEvaluationReminderRepository(pool)
	if p, err := r.PlanRun(ctx, sendDay, nextDay, dayAfterDay, model.ReminderSlotMain, t0); err != nil || p.Planned != 2 {
		t.Fatalf("plan: %+v %v", p, err)
	}
	d, err := r.ClaimNext(ctx, t0, time.Minute)
	if err != nil || d == nil {
		t.Fatalf("claim: %+v %v", d, err)
	}
	if items, err := r.ListValidItems(ctx, d.ID); err != nil || len(items) != 2 {
		t.Fatalf("items: %+v %v", items, err)
	}
	if ok, err := r.Finish(ctx, *d, model.ReminderOutcome{Status: model.ReminderSent, NotifiedGradeIDs: []string{g1}}); !ok || err != nil {
		t.Fatalf("finish sent: %v %v", ok, err)
	}
	if got := itemsByUser(t, setup); strings.Join(got[repoUserA+"|main"], ",") != "Otra:tomorrow:false,Prueba:tomorrow:true" {
		t.Fatalf("ítems: %v", got)
	}
	// CloseStale con ids (uuid[]) por protocolo simple.
	if _, err := r.PlanRun(ctx, sendDay, nextDay, dayAfterDay, model.ReminderSlotExtra, t0.Add(11*time.Hour)); err != nil {
		t.Fatal(err)
	}
	if n, err := r.CloseStale(ctx, nextDay, t0.Add(24*time.Hour)); err != nil || n != 1 {
		t.Fatalf("close stale: %d %v", n, err)
	}
}
