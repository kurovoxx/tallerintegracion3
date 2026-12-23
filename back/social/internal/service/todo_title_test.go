package service

import (
	"context"
	"errors"
	"strings"
	"testing"
)

func titleTestPtr(s string) *string { return &s }

func TestTodoTitle_300RunesAcceptedAnd301Rejected(t *testing.T) {
	gid, admin, _, _, store := todoSeamSetup()
	svc := NewTodoService(store)
	ctx := context.Background()

	exact := strings.Repeat("é", 300)
	created, err := svc.CreateTodo(ctx, gid, admin, "", exact, "", "", "", "")
	if err != nil {
		t.Fatalf("300 runas debe aceptarse al crear: %v", err)
	}
	if created.Task.Title != exact {
		t.Fatalf("título guardado no coincide: len=%d", len([]rune(created.Task.Title)))
	}
	tid := uuidStr(created.Task.ID)

	over := exact + "x"
	if _, err := svc.CreateTodo(ctx, gid, admin, "", over, "", "", "", ""); !errors.Is(err, ErrTitleTooLong) {
		t.Fatalf("301 runas al crear debe dar ErrTitleTooLong, got %v", err)
	}
	if _, err := svc.UpdateTodo(ctx, gid, admin, tid, &over, nil, nil, nil, nil); !errors.Is(err, ErrTitleTooLong) {
		t.Fatalf("301 runas al editar debe dar ErrTitleTooLong, got %v", err)
	}

	// El error no debe crear ni mutar tareas: sigue habiendo una sola.
	list, err := svc.ListTodos(ctx, gid, admin, "", "")
	if err != nil {
		t.Fatal(err)
	}
	if len(list) != 1 || list[0].Task.Title != exact {
		t.Fatalf("un título rechazado no debe mutar ni crear: %+v", list)
	}

	// 300 runas con espacios exteriores se aceptan y se guardan recortadas.
	spaced := "  " + strings.Repeat("á", 300) + "  "
	updated, err := svc.UpdateTodo(ctx, gid, admin, tid, titleTestPtr(spaced), nil, nil, nil, nil)
	if err != nil {
		t.Fatalf("editar con 300 runas debe aceptarse: %v", err)
	}
	if updated.Task.Title != strings.Repeat("á", 300) {
		t.Fatalf("título editado inesperado: %q", updated.Task.Title)
	}

	// Edit con título vacío/espacios no muta la tarea.
	blank := "   "
	if _, err := svc.UpdateTodo(ctx, gid, admin, tid, &blank, nil, nil, nil, nil); !errors.Is(err, ErrInvalidTitle) {
		t.Fatalf("título vacío al editar debe dar ErrInvalidTitle, got %v", err)
	}
	if _, err := svc.CreateTodo(ctx, gid, admin, "", blank, "", "", "", ""); !errors.Is(err, ErrInvalidTitle) {
		t.Fatalf("título vacío al crear debe dar ErrInvalidTitle, got %v", err)
	}
	list, err = svc.ListTodos(ctx, gid, admin, "", "")
	if err != nil || len(list) != 1 || list[0].Task.Title != strings.Repeat("á", 300) {
		t.Fatalf("título inválido no debe mutar: %+v err=%v", list, err)
	}
}
