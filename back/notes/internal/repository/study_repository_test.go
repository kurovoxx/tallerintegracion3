package repository

import (
	"errors"
	"strings"
	"testing"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

func TestValidateCardInputSupportsStandardAndDiagram(t *testing.T) {
	imageID := "drive-image"
	standard := model.StudyCardInput{FrontContent: "p", BackContent: "r"}
	if err := validateCardInput(standard); err != nil {
		t.Fatalf("tarjeta normal: %v", err)
	}

	empty := model.StudyCardInput{}
	if err := validateCardInput(empty); !errors.Is(err, ErrStudyInvalidCard) {
		t.Fatalf("err=%v, want ErrStudyInvalidCard", err)
	}

	diagram := model.StudyCardInput{
		CardType:         model.StudyCardTypeDiagram,
		FrontImageFileID: &imageID,
		Hotspots:         []model.DiagramHotspot{{ID: "z", X: 0.5, Y: 0.5, Text: "ok"}},
	}
	if err := validateCardInput(diagram); err != nil {
		t.Fatalf("tarjeta diagrama: %v", err)
	}

	noImage := diagram
	noImage.FrontImageFileID = nil
	if err := validateCardInput(noImage); !errors.Is(err, ErrStudyInvalidCard) {
		t.Fatalf("diagrama sin imagen err=%v, want ErrStudyInvalidCard", err)
	}

	noHotspots := diagram
	noHotspots.Hotspots = nil
	if err := validateCardInput(noHotspots); !errors.Is(err, ErrStudyInvalidCard) {
		t.Fatalf("diagrama sin zonas err=%v, want ErrStudyInvalidCard", err)
	}

	unknown := diagram
	unknown.CardType = "otro"
	if err := validateCardInput(unknown); !errors.Is(err, ErrStudyInvalidCard) {
		t.Fatalf("tipo desconocido err=%v, want ErrStudyInvalidCard", err)
	}
}

func TestStudyHotspotsArgOnlyPersistsForDiagram(t *testing.T) {
	hotspots := []model.DiagramHotspot{{ID: "z", X: 0.5, Y: 0.5, Text: "ok"}}

	standardJSON, err := studyHotspotsArg(model.StudyCardTypeStandard, hotspots)
	if err != nil {
		t.Fatal(err)
	}
	if string(standardJSON) != "[]" {
		t.Fatalf("standard hotspots=%s, want []", standardJSON)
	}

	diagramJSON, err := studyHotspotsArg(model.StudyCardTypeDiagram, hotspots)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(diagramJSON), `"text":"ok"`) {
		t.Fatalf("diagram hotspots=%s, want JSON con texto", diagramJSON)
	}

	emptyJSON, err := studyHotspotsArg(model.StudyCardTypeDiagram, nil)
	if err != nil {
		t.Fatal(err)
	}
	if string(emptyJSON) != "[]" {
		t.Fatalf("nil hotspots=%s, want []", emptyJSON)
	}
}
