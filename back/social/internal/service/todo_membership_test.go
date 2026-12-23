package service

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/model"
)

func todoSeamSetup() (gid, admin, member, stranger string, store *MemoryTodoStore) {
	gid, admin, member, stranger = uuid.NewString(), uuid.NewString(), uuid.NewString(), uuid.NewString()
	store = NewMemoryTodoStore()
	store.AddGroup(gid, admin, member)
	return gid, admin, member, stranger, store
}

func TestTodoMembership_Outsider403(t *testing.T) {
	gid, admin, _, stranger, store := todoSeamSetup()
	svc := NewTodoService(store)

	if _, err := svc.CreateTodo(context.Background(), gid, stranger, "", "T", "", "", "", ""); err != ErrForbidden {
		t.Fatalf("crear extraño debe dar ErrForbidden, got %v", err)
	}
	if _, err := svc.ListTodos(context.Background(), gid, stranger, "", ""); err != ErrForbidden {
		t.Fatalf("listar extraño debe dar ErrForbidden, got %v", err)
	}
	// Crea una como admin para probar update/delete.
	created, err := svc.CreateTodo(context.Background(), gid, admin, "", "T", "", "", "", "")
	if err != nil {
		t.Fatalf("crear admin: %v", err)
	}
	tid, _ := uuid.FromBytes(created.Task.ID.Bytes[:])
	title := "X"
	if _, err := svc.UpdateTodo(context.Background(), gid, stranger, tid.String(), &title, nil, nil, nil, nil); err != ErrForbidden {
		t.Fatalf("update extraño debe dar ErrForbidden, got %v", err)
	}
	if _, err := svc.DeleteTodo(context.Background(), gid, stranger, tid.String()); err != ErrForbidden {
		t.Fatalf("delete extraño debe dar ErrForbidden, got %v", err)
	}
}

func TestTodoAssignee_DebeSerMiembro(t *testing.T) {
	gid, admin, member, stranger, store := todoSeamSetup()
	svc := NewTodoService(store)

	if _, err := svc.CreateTodo(context.Background(), gid, admin, "", "T", "", stranger, "", ""); err != ErrAssigneeNotMember {
		t.Fatalf("asignado extraño debe dar ErrAssigneeNotMember, got %v", err)
	}
	created, err := svc.CreateTodo(context.Background(), gid, admin, "", "T", "", member, "", "")
	if err != nil {
		t.Fatalf("asignado miembro no debe fallar: %v", err)
	}
	tid, _ := uuid.FromBytes(created.Task.ID.Bytes[:])
	if _, err := svc.UpdateTodo(context.Background(), gid, admin, tid.String(), nil, nil, &stranger, nil, nil); err != ErrAssigneeNotMember {
		t.Fatalf("reasignar a extraño debe dar ErrAssigneeNotMember, got %v", err)
	}
	// Sin asignado sigue válido.
	if _, err := svc.CreateTodo(context.Background(), gid, admin, "", "Libre", "", "", "", ""); err != nil {
		t.Fatalf("sin asignado no debe fallar: %v", err)
	}
}

func TestTodoCrossGroup_404(t *testing.T) {
	gid, admin, _, _, store := todoSeamSetup()
	other := uuid.NewString()
	store.AddGroup(other, admin)
	svc := NewTodoService(store)

	created, err := svc.CreateTodo(context.Background(), gid, admin, "", "T", "", "", "", "")
	if err != nil {
		t.Fatalf("crear: %v", err)
	}
	tid, _ := uuid.FromBytes(created.Task.ID.Bytes[:])
	title := "X"
	if _, err := svc.UpdateTodo(context.Background(), other, admin, tid.String(), &title, nil, nil, nil, nil); err != ErrTodoNotFound {
		t.Fatalf("tarea de otro grupo debe dar ErrTodoNotFound, got %v", err)
	}
	if _, err := svc.DeleteTodo(context.Background(), other, admin, tid.String()); err != ErrTodoNotFound {
		t.Fatalf("delete de otro grupo debe dar ErrTodoNotFound, got %v", err)
	}
}

func TestTodoEffectivePermission(t *testing.T) {
	ctx := context.Background()
	gid, _, member, _, store := todoSeamSetup()
	svc := NewTodoService(store)
	for _, tc := range []struct {
		name                         string
		global, own, denied, allowed bool
	}{
		{"sin permiso", false, false, false, false},
		{"global activo", true, false, false, true},
		{"revocación individual", true, false, true, false},
		{"global apagado con permiso individual", false, true, false, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			store.SetPermissions(gid, member, model.EffectiveMemberPermissions(model.RoleMember,
				model.MemberPermissions{CanEditKanban: tc.own}, model.MemberPermissions{CanEditKanban: tc.global},
				model.MemberPermissionDenials{DenyEditKanban: tc.denied}))
			if _, err := svc.ListTodos(ctx, gid, member, "", ""); err != nil {
				t.Fatalf("lectura: %v", err)
			}
			task, err := svc.CreateTodo(ctx, gid, member, "", "T", "", "", "", "")
			if !tc.allowed {
				if err != ErrForbidden {
					t.Fatalf("crear: se esperaba ErrForbidden, got %v", err)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			if _, err := svc.DeleteTodo(ctx, gid, member, uuidStr(task.Task.ID)); err != nil {
				t.Fatalf("eliminar: %v", err)
			}
		})
	}
}
