package repository

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

// Integración con PostgreSQL real (NOTES_TEST_DATABASE_URL, base de prueba
// con init.sql + migraciones). Sin la variable, se salta.
func tutorTestPool(t *testing.T) *pgxpool.Pool {
	t.Helper()
	dsn := os.Getenv("NOTES_TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("NOTES_TEST_DATABASE_URL no definido")
	}
	// Misma configuración que producción (protocolo simple de pgx): así las
	// pruebas detectan diferencias de codificación de parámetros.
	pool, err := NewPool(context.Background(), dsn)
	if err != nil {
		t.Fatalf("pool: %v", err)
	}
	t.Cleanup(pool.Close)
	return pool
}

func insertTestNote(t *testing.T, pool *pgxpool.Pool, owner string) string {
	t.Helper()
	id := uuid.NewString()
	if _, err := pool.Exec(context.Background(),
		`INSERT INTO notes.notes (id, user_id, title, visibility) VALUES ($1, $2, 'nota de prueba', 'private')`, id, owner); err != nil {
		t.Fatalf("nota: %v", err)
	}
	t.Cleanup(func() {
		_, _ = pool.Exec(context.Background(), `DELETE FROM notes.notes WHERE id = $1`, id)
	})
	return id
}

// saveTurn: un intercambio en una conversación existente, con su turno.
func saveTurn(t *testing.T, repo *TutorConversationRepository, convID, user, note, q, a, key string) *model.TutorExchange {
	t.Helper()
	ctx := context.Background()
	token := uuid.NewString()
	ok, err := repo.AcquireTurn(ctx, convID, user, note, token, time.Minute)
	if err != nil || !ok {
		t.Fatalf("turno: %v %v", ok, err)
	}
	ex, err := repo.SaveExchange(ctx, model.TutorExchangeInput{ConversationID: convID, UserID: user, NoteID: note, Question: q, Answer: a, RequestID: key, LeaseToken: token})
	if err != nil {
		t.Fatal(err)
	}
	return ex
}

func TestTutorConversationRepository_Postgres(t *testing.T) {
	pool := tutorTestPool(t)
	ctx := context.Background()
	if err := VerifyTutorConversationSchema(ctx, pool); err != nil {
		t.Fatalf("migración 009: %v", err)
	}
	repo := NewTutorConversationRepository(pool)
	user, other := uuid.NewString(), uuid.NewString()
	note := insertTestNote(t, pool, user)
	note2 := insertTestNote(t, pool, user)

	// Primera pregunta: crea conversación + 2 mensajes en una transacción.
	ex, err := repo.SaveExchange(ctx, model.TutorExchangeInput{UserID: user, NoteID: note, Title: "Primera", Question: "p1", Answer: "r1", RequestID: "k1", AskedAt: time.Now()})
	if err != nil {
		t.Fatal(err)
	}
	conv := ex.Conversation
	if conv.MessageCount != 2 || ex.Question.Seq >= ex.Answer.Seq || conv.UserID != user || conv.NoteID != note {
		t.Fatalf("intercambio inesperado: %+v %+v %+v", conv, ex.Question, ex.Answer)
	}
	// La misma primera pregunta (reintento) no duplica la conversación.
	if _, err := repo.SaveExchange(ctx, model.TutorExchangeInput{UserID: user, NoteID: note, Title: "Primera", Question: "p1", Answer: "r1bis", RequestID: "k1"}); !errors.Is(err, ErrTutorExchangeExists) {
		t.Fatalf("reintento de la primera pregunta: %v", err)
	}
	// Seguimiento con turno.
	saveTurn(t, repo, conv.ID, user, note, "p2", "r2", "k2")
	// Sin turno (o con un token ajeno) no se puede guardar.
	if _, err := repo.SaveExchange(ctx, model.TutorExchangeInput{ConversationID: conv.ID, UserID: user, NoteID: note, Question: "p3", Answer: "r3", LeaseToken: "otro"}); !errors.Is(err, ErrTutorConversationGone) {
		t.Fatalf("guardar sin turno: %v", err)
	}
	// Mismo request_id en la conversación: no duplica.
	token := uuid.NewString()
	if ok, _ := repo.AcquireTurn(ctx, conv.ID, user, note, token, time.Minute); !ok {
		t.Fatal("turno libre")
	}
	if _, err := repo.SaveExchange(ctx, model.TutorExchangeInput{ConversationID: conv.ID, UserID: user, NoteID: note, Question: "p2", Answer: "otra", RequestID: "k2", LeaseToken: token}); !errors.Is(err, ErrTutorExchangeExists) {
		t.Fatalf("esperaba ErrTutorExchangeExists: %v", err)
	}
	_ = repo.ReleaseTurn(ctx, conv.ID, token)

	msgs, err := repo.MessagesBefore(ctx, conv.ID, 0, 100)
	if err != nil || len(msgs) != 4 {
		t.Fatalf("mensajes: %d %v", len(msgs), err)
	}
	for i, want := range []string{"p1", "r1", "p2", "r2"} {
		if msgs[i].Content != want {
			t.Fatalf("orden cronológico: %d=%q", i, msgs[i].Content)
		}
	}
	older, _ := repo.MessagesBefore(ctx, conv.ID, msgs[2].Seq, 100)
	if len(older) != 2 || older[0].Content != "p1" {
		t.Fatalf("página anterior: %+v", older)
	}
	found, err := repo.FindExchange(ctx, user, note, "k2")
	if err != nil || found == nil || found.Answer.Content != "r2" || found.Conversation.ID != conv.ID {
		t.Fatalf("FindExchange: %+v %v", found, err)
	}
	if f, _ := repo.FindExchange(ctx, other, note, "k2"); f != nil {
		t.Fatal("FindExchange no debe cruzar usuarios")
	}
	// Conversación ajena / de otro apunte: no se puede tomar el turno.
	if _, err := repo.AcquireTurn(ctx, conv.ID, other, note, "x", time.Minute); !errors.Is(err, ErrTutorConversationGone) {
		t.Fatalf("usuario ajeno: %v", err)
	}
	if _, err := repo.AcquireTurn(ctx, conv.ID, user, note2, "x", time.Minute); !errors.Is(err, ErrTutorConversationGone) {
		t.Fatalf("otro apunte: %v", err)
	}

	// Borrar: solo la propia, con sus mensajes.
	second, err := repo.Create(ctx, user, note, "Nueva conversación")
	if err != nil {
		t.Fatal(err)
	}
	if ok, _ := repo.Delete(ctx, other, note, conv.ID); ok {
		t.Fatal("no debe borrar una conversación ajena")
	}
	if ok, err := repo.Delete(ctx, user, note, conv.ID); !ok || err != nil {
		t.Fatalf("borrar: %v %v", ok, err)
	}
	var left int
	_ = pool.QueryRow(ctx, `SELECT count(*) FROM notes.ai_messages WHERE conversation_id = $1`, conv.ID).Scan(&left)
	if left != 0 {
		t.Fatalf("los mensajes deben borrarse en cascada: quedan %d", left)
	}
	// Borrar el apunte borra sus conversaciones (ON DELETE CASCADE).
	if _, err := pool.Exec(ctx, `DELETE FROM notes.notes WHERE id = $1`, note); err != nil {
		t.Fatal(err)
	}
	if c, _ := repo.Get(ctx, second.ID); c != nil {
		t.Fatal("las conversaciones del apunte borrado deben eliminarse")
	}
}

// Concurrencia real contra PostgreSQL: varias "réplicas" compiten por el
// turno de la misma conversación; solo una lo obtiene. Conversaciones
// distintas no se bloquean. El turno vencido se puede retomar.
func TestTutorConversationRepository_TurnoEntreReplicas(t *testing.T) {
	pool := tutorTestPool(t)
	ctx := context.Background()
	repo := NewTutorConversationRepository(pool)
	user := uuid.NewString()
	note := insertTestNote(t, pool, user)
	a, _ := repo.Create(ctx, user, note, "A")
	b, _ := repo.Create(ctx, user, note, "B")

	var wins int
	var mu sync.Mutex
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			ok, err := repo.AcquireTurn(ctx, a.ID, user, note, uuid.NewString(), time.Minute)
			if err != nil {
				t.Error(err)
			}
			if ok {
				mu.Lock()
				wins++
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
	if wins != 1 {
		t.Fatalf("exactamente una réplica debe obtener el turno: %d", wins)
	}
	if ok, _ := repo.AcquireTurn(ctx, b.ID, user, note, uuid.NewString(), time.Minute); !ok {
		t.Fatal("otra conversación no debe estar bloqueada")
	}
	// Turno vencido (réplica caída): se puede retomar.
	c, _ := repo.Create(ctx, user, note, "C")
	if ok, _ := repo.AcquireTurn(ctx, c.ID, user, note, "muerta", 200*time.Millisecond); !ok {
		t.Fatal("primer turno")
	}
	if ok, _ := repo.AcquireTurn(ctx, c.ID, user, note, "viva", time.Minute); ok {
		t.Fatal("el turno vigente no debe poder tomarse")
	}
	time.Sleep(400 * time.Millisecond)
	if ok, _ := repo.AcquireTurn(ctx, c.ID, user, note, "viva", time.Minute); !ok {
		t.Fatal("un turno vencido debe poder retomarse")
	}
	// La réplica que perdió el turno ya no puede guardar.
	if _, err := repo.SaveExchange(ctx, model.TutorExchangeInput{ConversationID: c.ID, UserID: user, NoteID: note, Question: "q", Answer: "a", LeaseToken: "muerta"}); !errors.Is(err, ErrTutorConversationGone) {
		t.Fatalf("turno perdido: %v", err)
	}
	// Liberar con un token ajeno no libera.
	_ = repo.ReleaseTurn(ctx, c.ID, "muerta")
	if ok, _ := repo.AcquireTurn(ctx, c.ID, user, note, "otra", time.Minute); ok {
		t.Fatal("liberar con token ajeno no debe liberar")
	}
}

// Misma primera pregunta enviada a la vez por varias réplicas: una sola
// conversación.
func TestTutorConversationRepository_PrimeraPreguntaConcurrente(t *testing.T) {
	pool := tutorTestPool(t)
	ctx := context.Background()
	repo := NewTutorConversationRepository(pool)
	user := uuid.NewString()
	note := insertTestNote(t, pool, user)
	var ok, dup int
	var mu sync.Mutex
	var wg sync.WaitGroup
	for i := 0; i < 6; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := repo.SaveExchange(ctx, model.TutorExchangeInput{UserID: user, NoteID: note, Title: "q", Question: "q", Answer: "a", RequestID: "misma-clave"})
			mu.Lock()
			defer mu.Unlock()
			switch {
			case err == nil:
				ok++
			case errors.Is(err, ErrTutorExchangeExists):
				dup++
			default:
				t.Error(err)
			}
		}()
	}
	wg.Wait()
	var convs int
	_ = pool.QueryRow(ctx, `SELECT count(*) FROM notes.ai_conversations WHERE user_id = $1`, user).Scan(&convs)
	if ok != 1 || dup != 5 || convs != 1 {
		t.Fatalf("una sola conversación: ok=%d dup=%d convs=%d", ok, dup, convs)
	}
}

// Paginación keyset: todas las conversaciones, sin repetir ni saltar.
func TestTutorConversationRepository_Paginacion(t *testing.T) {
	pool := tutorTestPool(t)
	ctx := context.Background()
	repo := NewTutorConversationRepository(pool)
	user := uuid.NewString()
	note := insertTestNote(t, pool, user)
	for i := 0; i < 7; i++ {
		if _, err := repo.Create(ctx, user, note, fmt.Sprintf("c%d", i)); err != nil {
			t.Fatal(err)
		}
	}
	seen := map[string]bool{}
	var after *model.TutorConversationKey
	for page := 0; page < 10; page++ {
		list, err := repo.ListByUserNote(ctx, user, note, after, 3)
		if err != nil {
			t.Fatal(err)
		}
		if len(list) == 0 {
			break
		}
		for _, c := range list {
			if seen[c.ID] {
				t.Fatalf("repetida: %s", c.ID)
			}
			seen[c.ID] = true
		}
		last := list[len(list)-1]
		after = &model.TutorConversationKey{UpdatedAt: last.UpdatedAt, ID: last.ID}
	}
	if len(seen) != 7 {
		t.Fatalf("deben recorrerse todas: %d", len(seen))
	}
}

// Eliminación de cuenta: borra todo el historial del usuario y, con la cuenta
// registrada en account_deletion_users, ninguna escritura posterior puede
// crear registros huérfanos.
func TestTutorConversationRepository_EliminacionDeCuenta(t *testing.T) {
	pool := tutorTestPool(t)
	ctx := context.Background()
	repo := NewTutorConversationRepository(pool)
	departing, other := uuid.NewString(), uuid.NewString()
	n1 := insertTestNote(t, pool, departing)
	n2 := insertTestNote(t, pool, other)
	for _, in := range []model.TutorExchangeInput{
		{UserID: departing, NoteID: n1, Title: "a", Question: "a", Answer: "a"},
		{UserID: departing, NoteID: n2, Title: "b", Question: "b", Answer: "b"},
		{UserID: other, NoteID: n2, Title: "c", Question: "c", Answer: "c"},
	} {
		if _, err := repo.SaveExchange(ctx, in); err != nil {
			t.Fatal(err)
		}
	}
	// Auth inicia el borrado (Notes registra la cuenta) y luego limpia.
	if _, err := pool.Exec(ctx, `INSERT INTO notes.account_deletion_users (user_id) VALUES ($1) ON CONFLICT DO NOTHING`, departing); err != nil {
		t.Fatalf("registrar borrado: %v", err)
	}
	t.Cleanup(func() {
		_, _ = pool.Exec(context.Background(), `DELETE FROM notes.account_deletion_users WHERE user_id = $1`, departing)
	})
	n, err := repo.DeleteByUser(ctx, departing)
	if err != nil || n != 2 {
		t.Fatalf("DeleteByUser: %d %v", n, err)
	}
	var mine, theirs int
	_ = pool.QueryRow(ctx, `SELECT count(*) FROM notes.ai_conversations WHERE user_id = $1`, departing).Scan(&mine)
	_ = pool.QueryRow(ctx, `SELECT count(*) FROM notes.ai_conversations WHERE user_id = $1`, other).Scan(&theirs)
	var orphanMsgs int
	_ = pool.QueryRow(ctx, `SELECT count(*) FROM notes.ai_messages m WHERE NOT EXISTS (SELECT 1 FROM notes.ai_conversations c WHERE c.id = m.conversation_id)`).Scan(&orphanMsgs)
	if mine != 0 || theirs != 1 || orphanMsgs != 0 {
		t.Fatalf("mine=%d theirs=%d huérfanos=%d", mine, theirs, orphanMsgs)
	}
	if _, err := repo.SaveExchange(ctx, model.TutorExchangeInput{UserID: departing, NoteID: n1, Title: "tarde", Question: "tarde", Answer: "x"}); !errors.Is(err, ErrTutorConversationGone) {
		t.Fatalf("una cuenta en eliminación no debe escribir: %v", err)
	}
	if _, err := repo.Create(ctx, departing, n1, "x"); !errors.Is(err, ErrTutorConversationGone) {
		t.Fatalf("ni crear conversaciones: %v", err)
	}
	// Idempotente.
	if n, err := repo.DeleteByUser(ctx, departing); err != nil || n != 0 {
		t.Fatalf("segunda limpieza: %d %v", n, err)
	}
}

// Carrera escritura en curso / limpieza de cuenta: DeleteByUser espera a que
// termine la escritura que ya tenía el bloqueo compartido y luego la borra;
// no queda ninguna conversación huérfana.
func TestTutorConversationRepository_LimpiezaEsperaEscrituraEnCurso(t *testing.T) {
	pool := tutorTestPool(t)
	ctx := context.Background()
	repo := NewTutorConversationRepository(pool)
	user := uuid.NewString()
	note := insertTestNote(t, pool, user)

	tx, err := pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	if err := userWriteGuard(ctx, tx, user); err != nil {
		t.Fatal(err)
	}
	if _, err := tx.Exec(ctx, `INSERT INTO notes.ai_conversations (user_id, note_id, title) VALUES ($1, $2, 'en curso')`, user, note); err != nil {
		t.Fatal(err)
	}
	// Auth inicia el borrado de la cuenta mientras la escritura sigue abierta.
	if _, err := pool.Exec(ctx, `INSERT INTO notes.account_deletion_users (user_id) VALUES ($1) ON CONFLICT DO NOTHING`, user); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_, _ = pool.Exec(context.Background(), `DELETE FROM notes.account_deletion_users WHERE user_id = $1`, user)
	})
	done := make(chan int64, 1)
	go func() {
		n, err := repo.DeleteByUser(ctx, user)
		if err != nil {
			t.Error(err)
		}
		done <- n
	}()
	select {
	case <-done:
		t.Fatal("la limpieza debe esperar a la escritura en curso")
	case <-time.After(300 * time.Millisecond):
	}
	if err := tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	if n := <-done; n != 1 {
		t.Fatalf("la limpieza debe borrar la conversación escrita en paralelo: %d", n)
	}
	var left int
	_ = pool.QueryRow(ctx, `SELECT count(*) FROM notes.ai_conversations WHERE user_id = $1`, user).Scan(&left)
	if left != 0 {
		t.Fatalf("no deben quedar huérfanos: %d", left)
	}
}

// Estados de adjuntos (migración 010): se guardan en la respuesta, solo
// metadatos, y vuelven al reabrir la conversación y al reintentar.
func TestTutorConversationRepository_EstadosDeAdjuntos(t *testing.T) {
	pool := tutorTestPool(t)
	ctx := context.Background()
	if err := VerifyTutorConsentSchema(ctx, pool); err != nil {
		t.Fatalf("migración 010: %v", err)
	}
	repo := NewTutorConversationRepository(pool)
	repo.EnableAttachmentMetadata()
	user := uuid.NewString()
	note := insertTestNote(t, pool, user)
	recs := []model.TutorAttachmentRecord{
		{ID: uuid.NewString(), Label: "Imagen 1", Name: "c.png", MimeType: "image/png", Status: "read"},
		{ID: uuid.NewString(), Label: "PDF 1", Name: "d.pdf", MimeType: "application/pdf", Status: "unreadable", Reason: "dañado"},
	}
	ex, err := repo.SaveExchange(ctx, model.TutorExchangeInput{UserID: user, NoteID: note, Title: "q", Question: "q", Answer: "a", RequestID: "adj-1", Attachments: recs})
	if err != nil {
		t.Fatal(err)
	}
	if len(ex.Answer.Attachments) != 2 || ex.Question.Attachments != nil {
		t.Fatalf("guardado: %+v / %+v", ex.Answer.Attachments, ex.Question.Attachments)
	}
	msgs, err := repo.MessagesBefore(ctx, ex.Conversation.ID, 0, 10)
	if err != nil || len(msgs) != 2 || len(msgs[1].Attachments) != 2 || msgs[1].Attachments[1].Reason != "dañado" {
		t.Fatalf("reabrir: %+v %v", msgs, err)
	}
	found, _ := repo.FindExchange(ctx, user, note, "adj-1")
	if found == nil || len(found.Answer.Attachments) != 2 {
		t.Fatalf("reintento: %+v", found)
	}
	var raw string
	_ = pool.QueryRow(ctx, `SELECT attachments::text FROM notes.ai_messages WHERE id = $1`, ex.Answer.ID).Scan(&raw)
	for _, k := range []string{`"label"`, `"status"`, `"mime_type"`} {
		if !strings.Contains(raw, k) {
			t.Fatalf("falta %s en %s", k, raw)
		}
	}
	if strings.Contains(raw, `"data"`) {
		t.Fatal("nunca se guarda contenido")
	}
	// Sin estados: NULL. Un repositorio sin la columna activada sigue
	// funcionando (base con 008 y sin 010).
	plain := NewTutorConversationRepository(pool)
	ex2, err := plain.SaveExchange(ctx, model.TutorExchangeInput{UserID: user, NoteID: note, Title: "q", Question: "q2", Answer: "a2", Attachments: recs})
	if err != nil || ex2.Answer.Attachments != nil {
		t.Fatalf("sin columna activada: %+v %v", ex2, err)
	}
	var isNull bool
	_ = pool.QueryRow(ctx, `SELECT attachments IS NULL FROM notes.ai_messages WHERE id = $1`, ex2.Answer.ID).Scan(&isNull)
	if !isNull {
		t.Fatal("sin activar no se escribe la columna")
	}
	// La columna solo admite un array JSON.
	if _, err := pool.Exec(ctx, `UPDATE notes.ai_messages SET attachments = '{"x":1}'::jsonb WHERE id = $1`, ex2.Answer.ID); err == nil {
		t.Fatal("el CHECK debe exigir un array")
	}
}
