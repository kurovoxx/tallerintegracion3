package service

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/drive"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

type fakeStudyStore struct {
	sets  map[string]*model.StudySet
	owner map[string]string
}

func (f *fakeStudyStore) VerifySchema(context.Context) error { return nil }
func (f *fakeStudyStore) EnsureDefaultTimers(context.Context, string) error {
	return nil
}
func (f *fakeStudyStore) ListTimers(context.Context, string) ([]model.StudyTimer, error) {
	return nil, nil
}
func (f *fakeStudyStore) CreateTimer(context.Context, string, string, int, int) (*model.StudyTimer, error) {
	return nil, nil
}
func (f *fakeStudyStore) UpdateTimer(context.Context, string, string, string, int, int) (*model.StudyTimer, error) {
	return nil, nil
}
func (f *fakeStudyStore) DeleteTimer(context.Context, string, string) error { return nil }
func (f *fakeStudyStore) ListSets(context.Context, string, string, string) ([]model.StudySet, error) {
	return nil, nil
}
func (f *fakeStudyStore) GetSet(_ context.Context, userID, id string) (*model.StudySet, error) {
	set, ok := f.sets[id]
	if !ok || f.owner[id] != userID {
		return nil, repository.ErrStudyNotFound
	}
	cop := *set
	cop.Cards = append([]model.StudyCard(nil), set.Cards...)
	return &cop, nil
}
func (f *fakeStudyStore) CreateSet(context.Context, string, string, *string, []model.StudyCardInput) (*model.StudySet, error) {
	return nil, nil
}
func (f *fakeStudyStore) UpdateSet(context.Context, string, string, string, *string, []model.StudyCardInput) (*model.StudySet, error) {
	return nil, nil
}
func (f *fakeStudyStore) DeleteSet(context.Context, string, string) error { return nil }
func (f *fakeStudyStore) ListQueue(context.Context, string, string, int) ([]model.StudyCard, error) {
	return nil, nil
}
func (f *fakeStudyStore) GetCardForUser(context.Context, string, string) (*model.StudyCard, error) {
	return nil, nil
}
func (f *fakeStudyStore) ApplyReview(context.Context, string, string, *model.StudyCard) (*model.StudyCard, error) {
	return nil, nil
}
func (f *fakeStudyStore) CreateSession(context.Context, string, model.StudySession) (*model.StudySession, error) {
	return nil, nil
}
func (f *fakeStudyStore) ListSessions(context.Context, string, time.Time) ([]model.StudySession, error) {
	return nil, nil
}

func TestCreatePublicShareLinkFreezesFlashcardSnapshot(t *testing.T) {
	ctx := context.Background()
	author := uuid.NewString()
	driveMock := drive.NewMockClient()
	fileID, _, err := driveMock.UploadAttachment(ctx, author, "note-1", "frente.png", "image/png", []byte("png-front"), false)
	if err != nil {
		t.Fatalf("upload front image: %v", err)
	}
	backFileID, _, err := driveMock.UploadAttachment(ctx, author, "note-1", "reverso.jpg", "image/jpeg", []byte("jpg-back"), false)
	if err != nil {
		t.Fatalf("upload back image: %v", err)
	}
	setID := uuid.NewString()
	set := &model.StudySet{
		ID:   setID,
		Name: "Cálculo",
		Cards: []model.StudyCard{
			{
				ID:               uuid.NewString(),
				SetID:            setID,
				FrontContent:     `Derivada de $x^2$`,
				BackContent:      `$2x$`,
				FrontImageFileID: &fileID,
				BackImageFileID:  &backFileID,
			},
			{
				ID:           uuid.NewString(),
				SetID:        setID,
				FrontContent: "Pregunta 2",
				BackContent:  "Respuesta 2",
			},
		},
	}
	store := &fakeStudyStore{
		sets:  map[string]*model.StudySet{setID: set},
		owner: map[string]string{setID: author},
	}
	svc := NewStudyService(store, driveMock)
	svc.SetPublicSnapshotStore(NewMemoryPublicStudySnapshotStore())
	svc.SetPublicViewerBaseURL("https://viewer.example/")

	link, err := svc.CreatePublicShareLink(ctx, author, setID)
	if err != nil {
		t.Fatalf("share link: %v", err)
	}
	if len(link.Token) < 32 {
		t.Fatalf("token demasiado corto: %q", link.Token)
	}
	if link.URL != "https://viewer.example/f/"+link.Token {
		t.Fatalf("url=%q", link.URL)
	}

	snapshot, err := svc.GetPublicFlashcardSnapshot(ctx, link.Token)
	if err != nil {
		t.Fatalf("get snapshot: %v", err)
	}
	if snapshot.Title != "Cálculo" || len(snapshot.Cards) != 2 {
		t.Fatalf("snapshot inesperado: %+v", snapshot)
	}
	first := snapshot.Cards[0]
	if !strings.Contains(first.FrontContent, "Derivada") || !strings.Contains(first.BackContent, "2x") {
		t.Fatalf("contenido no congelado: %+v", first)
	}
	if !strings.HasPrefix(first.FrontImageDataURL, "data:image/png;base64,") {
		t.Fatalf("imagen frontal no embebida: %q", first.FrontImageDataURL)
	}
	if !strings.HasPrefix(first.BackImageDataURL, "data:image/jpeg;base64,") {
		t.Fatalf("imagen reverso no embebida: %q", first.BackImageDataURL)
	}
	if snapshot.Cards[1].FrontImageDataURL != "" {
		t.Fatalf("tarjeta sin imagen no debe tener data URL: %+v", snapshot.Cards[1])
	}

	// El enlace debe permanecer congelado aunque el set vivo cambie.
	set.Name = "Renombrado"
	set.Cards[0].FrontContent = "Contenido nuevo"
	set.Cards = set.Cards[:1]
	frozen, err := svc.GetPublicFlashcardSnapshot(ctx, link.Token)
	if err != nil {
		t.Fatalf("get frozen snapshot: %v", err)
	}
	if frozen.Title != "Cálculo" || len(frozen.Cards) != 2 || frozen.Cards[0].FrontContent != first.FrontContent {
		t.Fatalf("el snapshot no debe cambiar con el set vivo: %+v", frozen)
	}
}

func TestCreatePublicShareLinkRejectsEmptyAndNonOwner(t *testing.T) {
	ctx := context.Background()
	author := uuid.NewString()
	other := uuid.NewString()
	emptyID := uuid.NewString()
	ownedID := uuid.NewString()
	store := &fakeStudyStore{
		sets: map[string]*model.StudySet{
			emptyID: {ID: emptyID, Name: "Vacío"},
			ownedID: {ID: ownedID, Name: "Con tarjeta", Cards: []model.StudyCard{{FrontContent: "f", BackContent: "b"}}},
		},
		owner: map[string]string{emptyID: author, ownedID: author},
	}
	svc := NewStudyService(store, drive.NewMockClient())
	svc.SetPublicSnapshotStore(NewMemoryPublicStudySnapshotStore())

	if _, err := svc.CreatePublicShareLink(ctx, author, emptyID); err == nil {
		t.Fatal("un set vacío no debe poder compartirse")
	} else if code := serviceCode(t, err); code != utils.ErrBadRequest {
		t.Fatalf("code=%q, want %q", code, utils.ErrBadRequest)
	}

	if _, err := svc.CreatePublicShareLink(ctx, other, ownedID); err == nil {
		t.Fatal("solo el dueño debe poder crear el enlace")
	} else if code := serviceCode(t, err); code != utils.ErrNotFound {
		t.Fatalf("code=%q, want %q", code, utils.ErrNotFound)
	}
}

func TestGetPublicFlashcardSnapshotMissingAndWithoutStore(t *testing.T) {
	ctx := context.Background()
	svc := NewStudyService(&fakeStudyStore{}, drive.NewMockClient())
	if _, err := svc.GetPublicFlashcardSnapshot(ctx, strings.Repeat("a", 43)); err == nil {
		t.Fatal("sin store debe fallar")
	} else if code := serviceCode(t, err); code != utils.ErrServiceUnavailable {
		t.Fatalf("code=%q, want %q", code, utils.ErrServiceUnavailable)
	}

	svc.SetPublicSnapshotStore(NewMemoryPublicStudySnapshotStore())
	if _, err := svc.GetPublicFlashcardSnapshot(ctx, strings.Repeat("a", 43)); err == nil {
		t.Fatal("token inexistente debe ser 404")
	} else if code := serviceCode(t, err); code != utils.ErrNotFound {
		t.Fatalf("code=%q, want %q", code, utils.ErrNotFound)
	}
}
