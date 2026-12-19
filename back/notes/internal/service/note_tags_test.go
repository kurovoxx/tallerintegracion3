package service

import (
	"context"
	"strings"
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
	career, err := normalizeNoteTags([]string{
		" #Educación de   Párvulos – Prosecución de Estudios ",
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(career) != 1 || career[0] != "educación de párvulos – prosecución de estudios" {
		t.Fatalf("etiqueta de carrera normalizada = %#v", career)
	}
	faculty, err := normalizeNoteTags([]string{
		"Facultad de Ciencias Jurídicas, Económicas y Administrativas",
	})
	if err != nil || len(faculty) != 1 {
		t.Fatalf("etiqueta de facultad no aceptada: %#v, %v", faculty, err)
	}
	if _, err := normalizeNoteTags([]string{"etiqueta/inválida"}); err == nil {
		t.Fatal("se esperaba rechazar caracteres no permitidos")
	}
	if _, err := normalizeNoteTags([]string{strings.Repeat("a", 101)}); err == nil {
		t.Fatal("se esperaba rechazar etiquetas de más de 100 caracteres")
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
		{"with-tag", owner, "public", []string{"educación de párvulos – prosecución de estudios"}},
		{"similar-tag", owner, "public", []string{"educación de párvulos – prosecución de estudios avanzado"}},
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

	items, _, err := store.ListPublic(ctx, reader, "", "", "#Educación de Párvulos – Prosecución de Estudios", "", 20)
	if err != nil {
		t.Fatal(err)
	}
	if len(items) != 1 || items[0].ID != "with-tag" {
		t.Fatalf("resultado por etiqueta = %#v, se esperaba solo with-tag", items)
	}
	if len(items[0].Tags) != 1 || items[0].Tags[0] != "educación de párvulos – prosecución de estudios" {
		t.Fatalf("etiquetas devueltas = %#v", items[0].Tags)
	}
}
