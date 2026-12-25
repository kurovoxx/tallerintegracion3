package service

import (
	"context"
	"errors"
	"strings"
	"testing"
)

func strPtrDesc(s string) *string { return &s }

func TestTodoDescription_PersistPatchAndClear(t *testing.T) {
	gid, admin, _, _, store := todoSeamSetup()
	svc := NewTodoService(store)
	ctx := context.Background()

	created, err := svc.CreateTodo(ctx, gid, admin, "", "Tarea", "", "", "", "  Detalle inicial  ")
	if err != nil {
		t.Fatal(err)
	}
	if !created.Task.Description.Valid || created.Task.Description.String != "Detalle inicial" {
		t.Fatalf("descripción al crear: %+v", created.Task.Description)
	}

	list, err := svc.ListTodos(ctx, gid, admin, "", "")
	if err != nil || len(list) != 1 || list[0].Task.Description.String != "Detalle inicial" {
		t.Fatalf("descripción al listar: %+v err=%v", list, err)
	}

	status := "done"
	updated, err := svc.UpdateTodo(ctx, gid, admin, uuidStr(created.Task.ID), nil, &status, nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	if updated.Task.Status != "done" || updated.Task.Description.String != "Detalle inicial" {
		t.Fatalf("editar otro campo debe conservar descripción: %+v", updated.Task)
	}

	cleared, err := svc.UpdateTodo(ctx, gid, admin, uuidStr(created.Task.ID), nil, nil, nil, nil, strPtrDesc("   "))
	if err != nil {
		t.Fatal(err)
	}
	if cleared.Task.Description.Valid {
		t.Fatalf("descripción vacía debe limpiar a NULL: %+v", cleared.Task.Description)
	}
}

func TestTodoDescription_NullLegacyAndValidation(t *testing.T) {
	gid, admin, _, _, store := todoSeamSetup()
	svc := NewTodoService(store)
	ctx := context.Background()

	legacy, err := svc.CreateTodo(ctx, gid, admin, "", "Antigua", "", "", "", "")
	if err != nil {
		t.Fatal(err)
	}
	if legacy.Task.Description.Valid {
		t.Fatalf("sin descripción debe viajar NULL: %+v", legacy.Task.Description)
	}
	if _, err := svc.UpdateTodo(ctx, gid, admin, uuidStr(legacy.Task.ID), nil, nil, nil, nil, strPtrDesc("Detalle nuevo")); err != nil {
		t.Fatalf("agregar descripción a tarea antigua: %v", err)
	}

	long := strings.Repeat("á", maxDescriptionRunes)
	okTask, err := svc.CreateTodo(ctx, gid, admin, "", "400 runas", "", "", "", long)
	if err != nil || okTask.Task.Description.String != long {
		t.Fatalf("400 runas debe aceptarse: err=%v", err)
	}
	if _, err := svc.CreateTodo(ctx, gid, admin, "", "Excede", "", "", "", long+"x"); !errors.Is(err, ErrDescriptionTooLong) {
		t.Fatalf("401 runas debe dar ErrDescriptionTooLong, got %v", err)
	}
	over := long + "x"
	if _, err := svc.UpdateTodo(ctx, gid, admin, uuidStr(legacy.Task.ID), nil, nil, nil, nil, &over); !errors.Is(err, ErrDescriptionTooLong) {
		t.Fatalf("update 401 runas debe dar ErrDescriptionTooLong, got %v", err)
	}
}

func TestSprintDescription_PersistPatchAndClear(t *testing.T) {
	gid, admin, member, _, store := sprintSeamSetup()
	svc := NewSprintService(store)
	ctx := context.Background()

	created, err := svc.CreateSprintTask(ctx, gid, admin, "", "Tarea", member, "", "", nil, "  Detalle sprint  ")
	if err != nil {
		t.Fatal(err)
	}
	if !created.Task.Description.Valid || created.Task.Description.String != "Detalle sprint" {
		t.Fatalf("descripción al crear: %+v", created.Task.Description)
	}

	list, err := svc.ListSprintTasks(ctx, gid, admin, "", "", "")
	if err != nil || len(list) != 1 || list[0].Task.Description.String != "Detalle sprint" {
		t.Fatalf("descripción al listar: %+v err=%v", list, err)
	}
	tid := uuidStr(created.Task.ID)

	title := "Tarea renombrada"
	updated, err := svc.UpdateSprintTask(ctx, gid, admin, tid, &title, nil, nil, nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	if updated.Task.Title != title || updated.Task.Description.String != "Detalle sprint" {
		t.Fatalf("editar otro campo debe conservar descripción: %+v", updated.Task)
	}

	onlyDesc := "Solo descripción"
	if updated, err = svc.UpdateSprintTask(ctx, gid, admin, tid, nil, nil, nil, nil, nil, &onlyDesc); err != nil {
		t.Fatalf("parchear solo descripción: %v", err)
	}
	if updated.Task.Description.String != onlyDesc {
		t.Fatalf("descripción actualizada: %+v", updated.Task.Description)
	}

	cleared, err := svc.UpdateSprintTask(ctx, gid, admin, tid, nil, nil, nil, nil, nil, strPtrDesc(""))
	if err != nil || cleared.Task.Description.Valid {
		t.Fatalf("limpiar descripción: err=%v desc=%+v", err, cleared.Task.Description)
	}

	legacy, err := svc.CreateSprintTask(ctx, gid, admin, "", "Antigua", member, "", "", nil, "")
	if err != nil || legacy.Task.Description.Valid {
		t.Fatalf("sin descripción debe viajar NULL: err=%v desc=%+v", err, legacy.Task.Description)
	}

	long := strings.Repeat("é", maxDescriptionRunes)
	if ok, err := svc.CreateSprintTask(ctx, gid, admin, "", "400 runas", member, "", "", nil, long); err != nil || ok.Task.Description.String != long {
		t.Fatalf("400 runas debe aceptarse: err=%v", err)
	}
	if _, err := svc.CreateSprintTask(ctx, gid, admin, "", "Excede", member, "", "", nil, long+"x"); !errors.Is(err, ErrDescriptionTooLong) {
		t.Fatalf("401 runas debe dar ErrDescriptionTooLong, got %v", err)
	}
	over := long + "x"
	if _, err := svc.UpdateSprintTask(ctx, gid, admin, tid, nil, nil, nil, nil, nil, &over); !errors.Is(err, ErrDescriptionTooLong) {
		t.Fatalf("update 401 runas debe dar ErrDescriptionTooLong, got %v", err)
	}
}
