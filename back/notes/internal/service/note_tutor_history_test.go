package service

import (
	"context"
	"errors"
	"testing"

	"github.com/google/uuid"
	notesv1 "github.com/kurovoxx/tallerintegracion3/back/notes/internal/gen/notesv1/v1"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/repository"
)

// Política (5_4_3): el historial del tutor se conserva mientras exista la
// cuenta y se borra al eliminarla definitivamente (AccountDeletionCleanup,
// antes de que Auth borre la identidad).

func saveTestExchange(t *testing.T, store TutorConversationStore, userID, noteID, q string) *model.TutorExchange {
	t.Helper()
	ex, err := store.SaveExchange(context.Background(), model.TutorExchangeInput{UserID: userID, NoteID: noteID, Title: q, Question: q, Answer: "r-" + q})
	if err != nil {
		t.Fatal(err)
	}
	return ex
}

func TestAccountDeletionCleanup_BorraElHistorialDelTutor(t *testing.T) {
	svc, _, _, _, _, _, _, _ := newTestService()
	store := NewMemoryTutorConversationStore()
	svc.SetTutorHistoryStore(store)
	fake := &accountDeletionStoreFake{}
	svc.SetAccountDeletionRepository(fake)

	departing, other := uuid.NewString(), uuid.NewString()
	n1, n2 := uuid.NewString(), uuid.NewString()
	saveTestExchange(t, store, departing, n1, "a1")
	saveTestExchange(t, store, departing, n2, "a2") // otro apunte
	kept := saveTestExchange(t, store, other, n1, "b1")

	if status := svc.AccountDeletionCleanup(context.Background(), departing); status != notesv1.AccountCleanupStatus_ACCOUNT_CLEANUP_STATUS_COMPLETE {
		t.Fatalf("status = %v", status)
	}
	if store.ConversationCount() != 1 || store.MessageCount() != 2 {
		t.Fatalf("solo deben quedar las conversaciones de otros usuarios: convs=%d msgs=%d", store.ConversationCount(), store.MessageCount())
	}
	if c, _ := store.Get(context.Background(), kept.Conversation.ID); c == nil {
		t.Fatal("la conversación de otro usuario debe conservarse")
	}
	// Ninguna escritura posterior de la cuenta eliminada (p. ej. una
	// respuesta que llega tarde) puede dejar registros huérfanos.
	_, err := store.SaveExchange(context.Background(), model.TutorExchangeInput{UserID: departing, NoteID: n1, Title: "tarde", Question: "tarde", Answer: "x"})
	if !errors.Is(err, repository.ErrTutorConversationGone) {
		t.Fatalf("una cuenta eliminada no debe poder escribir: %v", err)
	}
	if _, err := store.Create(context.Background(), departing, n1, "x"); !errors.Is(err, repository.ErrTutorConversationGone) {
		t.Fatalf("tampoco crear conversaciones vacías: %v", err)
	}
}

type failingTutorHistoryStore struct {
	*MemoryTutorConversationStore
}

func (f failingTutorHistoryStore) DeleteByUser(context.Context, string) (int64, error) {
	return 0, errors.New("base caída")
}

// Si no se puede borrar el historial, la limpieza queda PENDING: Auth no
// borra la identidad y reintenta (nunca quedan conversaciones huérfanas).
func TestAccountDeletionCleanup_FalloAlBorrarHistorialQuedaPendiente(t *testing.T) {
	svc, _, _, _, _, _, _, _ := newTestService()
	store := failingTutorHistoryStore{NewMemoryTutorConversationStore()}
	svc.SetTutorHistoryStore(store)
	fake := &accountDeletionStoreFake{}
	svc.SetAccountDeletionRepository(fake)
	user := uuid.NewString()
	saveTestExchange(t, store, user, uuid.NewString(), "q")

	if status := svc.AccountDeletionCleanup(context.Background(), user); status != notesv1.AccountCleanupStatus_ACCOUNT_CLEANUP_STATUS_PENDING {
		t.Fatalf("status = %v, esperaba PENDING", status)
	}
	if fake.completed != 0 {
		t.Fatal("no debe marcarse la limpieza como completa")
	}
}

// Sin migración 009 (sin historial configurado) la limpieza sigue igual.
func TestAccountDeletionCleanup_SinHistorialConfigurado(t *testing.T) {
	svc, _, _, _, _, _, _, _ := newTestService()
	svc.SetAccountDeletionRepository(&accountDeletionStoreFake{})
	if status := svc.AccountDeletionCleanup(context.Background(), uuid.NewString()); status != notesv1.AccountCleanupStatus_ACCOUNT_CLEANUP_STATUS_COMPLETE {
		t.Fatalf("status = %v", status)
	}
}
