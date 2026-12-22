package service

import (
	"context"
	"errors"
	"testing"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

func TestUpdateWithTagsAddsRemovesAndClears(t *testing.T) {
	svc, driveMock, noteStore, _, _, _, _, _ := newTestService()
	ctx := context.Background()
	userID := uuid.NewString()
	content := "contenido inicial"
	note, err := svc.CreateWithTags(ctx, userID, "Apunte", nil, "private", &content, []string{"#Cálculo", "Ejemplo"}, "")
	if err != nil {
		t.Fatalf("create failed: %v", err)
	}

	// Reemplaza etiquetas (quitar una, agregar otra) sin tocar título/config.
	updateTags := []string{"Cálculo", "Nueva Etiqueta"}
	updated, err := svc.UpdateWithTagsAndExpectedVersion(ctx, userID, note.ID, nil, nil, nil, &updateTags, note.Version, "")
	if err != nil {
		t.Fatalf("update tags failed: %v", err)
	}
	want := []string{"cálculo", "nueva etiqueta"}
	if len(updated.Tags) != len(want) || updated.Tags[0] != want[0] || updated.Tags[1] != want[1] {
		t.Fatalf("tags devueltas = %#v, want %#v", updated.Tags, want)
	}
	stored, err := noteStore.GetByID(ctx, note.ID)
	if err != nil || stored == nil {
		t.Fatalf("get stored failed: %v", err)
	}
	if len(stored.Tags) != len(want) || stored.Tags[0] != want[0] || stored.Tags[1] != want[1] {
		t.Fatalf("tags persistidas = %#v, want %#v", stored.Tags, want)
	}

	// Omitir tags conserva las actuales.
	newTitle := "Apunte renombrado"
	updated2, err := svc.UpdateWithExpectedVersion(ctx, userID, note.ID, &newTitle, nil, nil, updated.Version, "")
	if err != nil {
		t.Fatalf("update sin tags failed: %v", err)
	}
	stored, err = noteStore.GetByID(ctx, note.ID)
	if err != nil || stored == nil {
		t.Fatalf("get stored failed: %v", err)
	}
	if len(stored.Tags) != len(want) || stored.Tags[0] != want[0] || stored.Tags[1] != want[1] {
		t.Fatalf("omitir tags debió conservar %#v, got %#v", want, stored.Tags)
	}

	// Slice vacío borra todas las etiquetas.
	empty := []string{}
	updated3, err := svc.UpdateWithTagsAndExpectedVersion(ctx, userID, note.ID, nil, nil, nil, &empty, updated2.Version, "")
	if err != nil {
		t.Fatalf("clear tags failed: %v", err)
	}
	if len(updated3.Tags) != 0 {
		t.Fatalf("tags devueltas tras limpiar = %#v", updated3.Tags)
	}
	stored, err = noteStore.GetByID(ctx, note.ID)
	if err != nil || stored == nil {
		t.Fatalf("get stored failed: %v", err)
	}
	if len(stored.Tags) != 0 {
		t.Fatalf("tags persistidas tras limpiar = %#v", stored.Tags)
	}

	// Editar solo etiquetas no altera el contenido en Drive.
	driveContent, err := driveMock.GetFileContent(ctx, userID, *stored.ExternalFileID)
	if err != nil {
		t.Fatalf("drive content failed: %v", err)
	}
	if driveContent != content {
		t.Fatalf("contenido Drive cambió: %q, want %q", driveContent, content)
	}
}

func TestUpdateWithTagsValidatesAndIsAtomic(t *testing.T) {
	svc, _, noteStore, _, _, _, _, _ := newTestService()
	ctx := context.Background()
	userID := uuid.NewString()
	note, err := svc.CreateWithTags(ctx, userID, "Apunte", nil, "private", nil, []string{"cálculo", "ejemplo"}, "")
	if err != nil {
		t.Fatalf("create failed: %v", err)
	}

	invalid := []string{"etiqueta/inválida"}
	_, err = svc.UpdateWithTagsAndExpectedVersion(ctx, userID, note.ID, nil, nil, nil, &invalid, note.Version, "")
	var se *ServiceError
	if !errors.As(err, &se) || se.Code != utils.ErrBadRequest {
		t.Fatalf("etiqueta inválida debe devolver bad_request, got %v", err)
	}
	stored, err := noteStore.GetByID(ctx, note.ID)
	if err != nil || stored == nil {
		t.Fatalf("get stored failed: %v", err)
	}
	if stored.Version != note.Version || len(stored.Tags) != 2 {
		t.Fatalf("etiqueta inválida no debe mutar la nota: version=%d tags=%#v", stored.Version, stored.Tags)
	}

	// Versión desfasada: no se reemplazan las etiquetas.
	nextTags := []string{"otra"}
	_, err = svc.UpdateWithTagsAndExpectedVersion(ctx, userID, note.ID, nil, nil, nil, &nextTags, note.Version+1, "")
	if !errors.As(err, &se) || se.Code != utils.ErrConflict {
		t.Fatalf("versión stale debe devolver conflict, got %v", err)
	}
	stored, err = noteStore.GetByID(ctx, note.ID)
	if err != nil || stored == nil {
		t.Fatalf("get stored failed: %v", err)
	}
	if len(stored.Tags) != 2 || stored.Tags[0] != "cálculo" || stored.Tags[1] != "ejemplo" {
		t.Fatalf("conflicto de versión no debe mutar etiquetas: %#v", stored.Tags)
	}

	// Más de 10 etiquetas se rechaza.
	tooMany := make([]string, 0, 11)
	for i := 0; i < 11; i++ {
		tooMany = append(tooMany, string(rune('a'+i)))
	}
	_, err = svc.UpdateWithTagsAndExpectedVersion(ctx, userID, note.ID, nil, nil, nil, &tooMany, note.Version, "")
	if !errors.As(err, &se) || se.Code != utils.ErrBadRequest {
		t.Fatalf("más de 10 etiquetas debe devolver bad_request, got %v", err)
	}
}
