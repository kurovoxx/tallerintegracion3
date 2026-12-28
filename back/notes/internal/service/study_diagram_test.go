package service

import (
	"context"
	"math"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/drive"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

type capturingStudyStore struct {
	fakeStudyStore
	cards []model.StudyCardInput
}

func (c *capturingStudyStore) CreateSet(_ context.Context, _ string, name string, subjectID *string, cards []model.StudyCardInput) (*model.StudySet, error) {
	c.cards = cards
	return &model.StudySet{ID: uuid.NewString(), Name: name, SubjectID: subjectID}, nil
}

func (c *capturingStudyStore) UpdateSet(_ context.Context, _ string, _ string, name string, subjectID *string, cards []model.StudyCardInput) (*model.StudySet, error) {
	c.cards = cards
	return &model.StudySet{ID: uuid.NewString(), Name: name, SubjectID: subjectID}, nil
}

func TestCreateSetAllowsMixedStandardAndDiagramCards(t *testing.T) {
	ctx := context.Background()
	store := &capturingStudyStore{}
	svc := NewStudyService(store, drive.NewMockClient())
	userID := uuid.NewString()
	imageID := "drive-image-1"

	_, err := svc.CreateSet(ctx, userID, "Biología", nil, []model.StudyCardInput{
		{FrontContent: "Normal 1", BackContent: "Respuesta 1"},
		{
			CardType:         model.StudyCardTypeDiagram,
			FrontImageFileID: &imageID,
			Hotspots: []model.DiagramHotspot{
				{ID: "z1", X: 0.25, Y: 0.5, DX: 0.1, DY: -0.1, Text: "**Núcleo**"},
			},
		},
		{FrontContent: "Normal 2", BackContent: "Respuesta 2"},
		{CardType: "DIAGRAM", FrontImageFileID: &imageID, Hotspots: []model.DiagramHotspot{
			{X: 0.1, Y: 0.2, DX: 0.3, DY: 0.4, Text: "Mitocondria"},
		}},
	})
	if err != nil {
		t.Fatalf("CreateSet: %v", err)
	}
	if len(store.cards) != 4 {
		t.Fatalf("cards=%d, want 4", len(store.cards))
	}

	standard := store.cards[0]
	if standard.CardType != model.StudyCardTypeStandard || len(standard.Hotspots) != 0 {
		t.Fatalf("tarjeta normal inesperada: %+v", standard)
	}

	diagram := store.cards[1]
	if diagram.CardType != model.StudyCardTypeDiagram || len(diagram.Hotspots) != 1 {
		t.Fatalf("tarjeta diagrama inesperada: %+v", diagram)
	}
	if diagram.Hotspots[0].ID != "z1" || diagram.Hotspots[0].Text != "**Núcleo**" {
		t.Fatalf("hotspot inesperado: %+v", diagram.Hotspots[0])
	}
	if diagram.FrontContent != "" || diagram.BackContent != "" {
		t.Fatalf("diagrama no debe conservar texto suelto: %+v", diagram)
	}

	third := store.cards[2]
	if third.CardType != model.StudyCardTypeStandard || len(third.Hotspots) != 0 {
		t.Fatalf("tarjeta normal 2 inesperada: %+v", third)
	}

	fourth := store.cards[3]
	if fourth.CardType != model.StudyCardTypeDiagram || len(fourth.Hotspots) != 1 {
		t.Fatalf("tarjeta diagrama 2 inesperada: %+v", fourth)
	}
	if strings.TrimSpace(fourth.Hotspots[0].ID) == "" {
		t.Fatal("se esperaba generar un ID para el hotspot sin ID")
	}
}

func TestValidateStudyCardsRejectsInvalidDiagramCards(t *testing.T) {
	imageID := "drive-image"
	longText := strings.Repeat("a", studyMaxHotspotTextRunes+1)
	tooMany := make([]model.DiagramHotspot, studyMaxHotspotsPerCard+1)
	for i := range tooMany {
		tooMany[i] = model.DiagramHotspot{ID: string(rune('a' + i)), X: 0.5, Y: 0.5, Text: "ok"}
	}

	cases := []struct {
		name  string
		cards []model.StudyCardInput
	}{
		{
			name: "tipo inválido",
			cards: []model.StudyCardInput{{
				CardType: "otro", FrontContent: "x", BackContent: "y",
			}},
		},
		{
			name: "diagrama sin imagen",
			cards: []model.StudyCardInput{{
				CardType: model.StudyCardTypeDiagram,
				Hotspots: []model.DiagramHotspot{{X: 0.5, Y: 0.5, Text: "ok"}},
			}},
		},
		{
			name: "diagrama sin zonas",
			cards: []model.StudyCardInput{{
				CardType:         model.StudyCardTypeDiagram,
				FrontImageFileID: &imageID,
			}},
		},
		{
			name: "x fuera de rango",
			cards: []model.StudyCardInput{{
				CardType:         model.StudyCardTypeDiagram,
				FrontImageFileID: &imageID,
				Hotspots:         []model.DiagramHotspot{{X: 1.2, Y: 0.5, Text: "ok"}},
			}},
		},
		{
			name: "y negativa",
			cards: []model.StudyCardInput{{
				CardType:         model.StudyCardTypeDiagram,
				FrontImageFileID: &imageID,
				Hotspots:         []model.DiagramHotspot{{X: 0.5, Y: -0.1, Text: "ok"}},
			}},
		},
		{
			name: "x NaN",
			cards: []model.StudyCardInput{{
				CardType:         model.StudyCardTypeDiagram,
				FrontImageFileID: &imageID,
				Hotspots:         []model.DiagramHotspot{{X: math.NaN(), Y: 0.5, Text: "ok"}},
			}},
		},
		{
			name: "dx fuera de rango",
			cards: []model.StudyCardInput{{
				CardType:         model.StudyCardTypeDiagram,
				FrontImageFileID: &imageID,
				Hotspots:         []model.DiagramHotspot{{X: 0.5, Y: 0.5, DX: 1.5, Text: "ok"}},
			}},
		},
		{
			name: "texto vacío",
			cards: []model.StudyCardInput{{
				CardType:         model.StudyCardTypeDiagram,
				FrontImageFileID: &imageID,
				Hotspots:         []model.DiagramHotspot{{X: 0.5, Y: 0.5, Text: "   "}},
			}},
		},
		{
			name: "texto demasiado largo",
			cards: []model.StudyCardInput{{
				CardType:         model.StudyCardTypeDiagram,
				FrontImageFileID: &imageID,
				Hotspots:         []model.DiagramHotspot{{ID: "z", X: 0.5, Y: 0.5, Text: longText}},
			}},
		},
		{
			name: "IDs repetidos",
			cards: []model.StudyCardInput{{
				CardType:         model.StudyCardTypeDiagram,
				FrontImageFileID: &imageID,
				Hotspots: []model.DiagramHotspot{
					{ID: "z", X: 0.2, Y: 0.2, Text: "a"},
					{ID: "z", X: 0.8, Y: 0.8, Text: "b"},
				},
			}},
		},
		{
			name: "demasiadas zonas",
			cards: []model.StudyCardInput{{
				CardType:         model.StudyCardTypeDiagram,
				FrontImageFileID: &imageID,
				Hotspots:         tooMany,
			}},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := validateStudyCards(tc.cards)
			if err == nil {
				t.Fatal("se esperaba error de validación")
			}
			if code := serviceCode(t, err); code != utils.ErrBadRequest {
				t.Fatalf("code=%q, want %q", code, utils.ErrBadRequest)
			}
		})
	}
}

func TestUpdateSetAllowsConvertingStandardToDiagramAndBack(t *testing.T) {
	ctx := context.Background()
	store := &capturingStudyStore{}
	svc := NewStudyService(store, drive.NewMockClient())
	userID := uuid.NewString()
	setID := uuid.NewString()
	cardID := uuid.NewString()
	imageID := "drive-image"

	_, err := svc.UpdateSet(ctx, userID, setID, "Set", nil, []model.StudyCardInput{
		{
			ID:               &cardID,
			CardType:         model.StudyCardTypeDiagram,
			FrontImageFileID: &imageID,
			FrontContent:     "texto viejo",
			Hotspots:         []model.DiagramHotspot{{ID: "a", X: 0.3, Y: 0.4, Text: "parte"}},
		},
	})
	if err != nil {
		t.Fatalf("UpdateSet a diagrama: %v", err)
	}
	if store.cards[0].CardType != model.StudyCardTypeDiagram || store.cards[0].FrontContent != "" {
		t.Fatalf("conversión a diagrama inesperada: %+v", store.cards[0])
	}

	_, err = svc.UpdateSet(ctx, userID, setID, "Set", nil, []model.StudyCardInput{
		{
			ID:           &cardID,
			CardType:     model.StudyCardTypeStandard,
			FrontContent: "Nueva pregunta",
			BackContent:  "Nueva respuesta",
			Hotspots:     []model.DiagramHotspot{{ID: "x", X: 0.1, Y: 0.1, Text: "sobra"}},
		},
	})
	if err != nil {
		t.Fatalf("UpdateSet a normal: %v", err)
	}
	if store.cards[0].CardType != model.StudyCardTypeStandard || len(store.cards[0].Hotspots) != 0 {
		t.Fatalf("conversión a normal inesperada: %+v", store.cards[0])
	}
}

func TestCreatePublicShareLinkFreezesDiagramCard(t *testing.T) {
	ctx := context.Background()
	author := uuid.NewString()
	driveMock := drive.NewMockClient()
	imageID, _, err := driveMock.UploadAttachment(ctx, author, "note-diagram", "mapa.png", "image/png", []byte("png-diagram"), false)
	if err != nil {
		t.Fatalf("upload image: %v", err)
	}
	setID := uuid.NewString()
	set := &model.StudySet{
		ID:   setID,
		Name: "Anatomía",
		Cards: []model.StudyCard{
			{
				ID:               uuid.NewString(),
				SetID:            setID,
				CardType:         model.StudyCardTypeDiagram,
				FrontImageFileID: &imageID,
				Hotspots: []model.DiagramHotspot{
					{ID: "corazon", X: 0.4, Y: 0.35, DX: 0.1, DY: -0.05, Text: "**Corazón** <script>alert(1)</script>"},
				},
			},
			{
				ID:           uuid.NewString(),
				SetID:        setID,
				FrontContent: "Pregunta normal",
				BackContent:  "Respuesta normal",
			},
		},
	}
	store := &fakeStudyStore{
		sets:  map[string]*model.StudySet{setID: set},
		owner: map[string]string{setID: author},
	}
	svc := NewStudyService(store, driveMock)
	svc.SetPublicSnapshotStore(NewMemoryPublicStudySnapshotStore())

	link, err := svc.CreatePublicShareLink(ctx, author, setID)
	if err != nil {
		t.Fatalf("share link: %v", err)
	}
	snapshot, err := svc.GetPublicFlashcardSnapshot(ctx, link.Token)
	if err != nil {
		t.Fatalf("get snapshot: %v", err)
	}
	if len(snapshot.Cards) != 2 {
		t.Fatalf("cards=%d, want 2", len(snapshot.Cards))
	}

	diagram := snapshot.Cards[0]
	if diagram.CardType != model.StudyCardTypeDiagram {
		t.Fatalf("card_type=%q, want diagram", diagram.CardType)
	}
	if len(diagram.Hotspots) != 1 {
		t.Fatalf("hotspots=%d, want 1", len(diagram.Hotspots))
	}
	hotspot := diagram.Hotspots[0]
	if hotspot.ID != "corazon" || hotspot.X != 0.4 || hotspot.Y != 0.35 || hotspot.DX != 0.1 || hotspot.DY != -0.05 {
		t.Fatalf("hotspot inesperado: %+v", hotspot)
	}
	if !strings.Contains(hotspot.Text, "Corazón") || strings.Contains(hotspot.Text, "<script>") {
		t.Fatalf("texto de hotspot sin sanitizar: %q", hotspot.Text)
	}
	if !strings.HasPrefix(diagram.FrontImageDataURL, "data:image/png;base64,") {
		t.Fatalf("imagen del diagrama no embebida: %q", diagram.FrontImageDataURL)
	}

	normal := snapshot.Cards[1]
	if normal.CardType != model.StudyCardTypeStandard {
		t.Fatalf("card_type=%q, want standard", normal.CardType)
	}
	if len(normal.Hotspots) != 0 {
		t.Fatalf("tarjeta normal no debe tener hotspots: %+v", normal.Hotspots)
	}
}
