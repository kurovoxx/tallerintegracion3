package service

import (
	"context"
	"testing"
)

func TestNormalizeNoteTags(t *testing.T) {
	got, err := normalizeNoteTags([]string{" #Ola ", "ola", "Cálculo_2"})
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 2 || got[0] != "ola" || got[1] != "cálculo_2" {
		t.Fatalf("tags normalizadas = %#v", got)
	}
	if _, err := normalizeNoteTags([]string{"con espacios"}); err == nil {
		t.Fatal("se esperaba rechazar una etiqueta con espacios")
	}
	if _, err := normalizeNoteTags([]string{
		"uno", "dos", "tres", "cuatro", "cinco",
		"seis", "siete", "ocho", "nueve", "diez", "once",
	}); err == nil {
		t.Fatal("se esperaba rechazar más de 10 etiquetas")
	}
}

func TestMemoryListPublicFiltraPorEtiquetaExacta(t *testing.T) {
	store := NewMemoryNoteStore()
	ctx := context.Background()
	owner := "owner"
	reader := "reader"
	fileID := "drive-file"

	for _, tc := range []struct {
		id         string
		userID     string
		visibility string
		tags       []string
	}{
		{"with-tag", owner, "public", []string{"ola"}},
		{"similar-tag", owner, "public", []string{"olario"}},
		{"private-tag", owner, "private", []string{"ola"}},
		{"own-tag", reader, "public", []string{"ola"}},
	} {
		if _, err := store.Create(ctx, tc.id, tc.userID, nil, tc.id, &fileID, tc.visibility, nil, "synced"); err != nil {
			t.Fatal(err)
		}
		if err := store.SetTags(ctx, tc.id, tc.userID, tc.tags); err != nil {
			t.Fatal(err)
		}
	}

	items, _, err := store.ListPublic(ctx, reader, "", "", "#ola", "", 20)
	if err != nil {
		t.Fatal(err)
	}
	if len(items) != 1 || items[0].ID != "with-tag" {
		t.Fatalf("resultado por etiqueta = %#v, se esperaba solo with-tag", items)
	}
	if len(items[0].Tags) != 1 || items[0].Tags[0] != "ola" {
		t.Fatalf("etiquetas devueltas = %#v", items[0].Tags)
	}
}
