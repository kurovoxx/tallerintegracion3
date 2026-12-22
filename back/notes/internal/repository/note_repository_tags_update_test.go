package repository

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5"
)

func TestNoteRepositoryUpdateWithTagsReplacesTagsInSameDBTX(t *testing.T) {
	ctx := context.Background()
	db := &fakeDBTX{
		updateRow: fakeRow{scan: func(dest ...any) error {
			*(dest[0].(*string)) = "note-1"
			*(dest[1].(*string)) = "user-1"
			*(dest[3].(*string)) = "título"
			*(dest[5].(*string)) = "private"
			*(dest[9].(*int64)) = 5
			return nil
		}},
	}
	repo := &NoteRepository{}
	note, err := repo.UpdateWithTags(ctx, db, "note-1", nil, nil, []string{"cálculo", "álgebra"}, 4)
	if err != nil {
		t.Fatalf("update with tags no debe fallar: %v", err)
	}
	if note == nil || note.Version != 5 {
		t.Fatalf("esperaba versión 5, got %+v", note)
	}
	if len(note.Tags) != 2 || note.Tags[0] != "cálculo" || note.Tags[1] != "álgebra" {
		t.Fatalf("tags devueltas inesperadas: %#v", note.Tags)
	}
	if len(db.queries) != 1 || !strings.Contains(db.queries[0], "version = version + 1") {
		t.Fatalf("esperaba UPDATE condicional por versión, got %#v", db.queries)
	}
	if len(db.execs) != 3 {
		t.Fatalf("esperaba DELETE + 2 INSERT de tags en el mismo DBTX, got %d", len(db.execs))
	}
	if !strings.Contains(db.execs[0], "DELETE FROM notes.note_tags") {
		t.Fatalf("primera ejecución debe limpiar tags: %s", db.execs[0])
	}
	for i, want := range []string{"cálculo", "álgebra"} {
		if !strings.Contains(db.execs[i+1], "INSERT INTO notes.note_tags") {
			t.Fatalf("ejecución %d debe insertar tag: %s", i+1, db.execs[i+1])
		}
		if len(db.execArgs[i+1]) != 2 || db.execArgs[i+1][1] != want {
			t.Fatalf("args insert tag inesperados: %#v", db.execArgs[i+1])
		}
	}
}

func TestNoteRepositoryUpdateWithTagsConflictDoesNotTouchTags(t *testing.T) {
	ctx := context.Background()
	db := &fakeDBTX{
		updateRow: fakeRow{scan: func(dest ...any) error { return pgx.ErrNoRows }},
		existsRow: fakeRow{scan: func(dest ...any) error {
			*(dest[0].(*bool)) = true
			return nil
		}},
	}
	repo := &NoteRepository{}
	_, err := repo.UpdateWithTags(ctx, db, "note-1", nil, nil, []string{"otra"}, 3)
	if !errors.Is(err, ErrConflict) {
		t.Fatalf("esperaba ErrConflict, got %v", err)
	}
	if len(db.execs) != 0 {
		t.Fatalf("un conflicto de versión no debe mutar note_tags, got execs=%#v", db.execs)
	}
}
