package http

import (
	"context"
	"net/http"
	"strings"
	"testing"

	"github.com/google/uuid"
)

func TestTodoTitleRoutes_Contract(t *testing.T) {
	e := newTasksEnv()
	admin, member := uuid.NewString(), uuid.NewString()
	gid := uuid.NewString()
	e.tStore.AddGroup(gid, admin, member)
	e.sStore.AddGroup(gid, admin, member)

	exact := strings.Repeat("é", 300)
	over := exact + "x"

	// Crear con 300 runas se acepta.
	w := e.do(http.MethodPost, "/groups/"+gid+"/todo", admin, map[string]any{
		"title": exact,
	})
	expect(t, w, http.StatusCreated)
	data := decode(t, w)["data"].(map[string]any)
	if data["title"] != exact {
		t.Fatalf("título de 300 runas alterado: len=%d", len([]rune(data["title"].(string))))
	}
	tid := data["id"].(string)

	// Crear con 301 runas: 400 con código y mensaje consistentes.
	w = e.do(http.MethodPost, "/groups/"+gid+"/todo", admin, map[string]any{
		"title": over,
	})
	expect(t, w, http.StatusBadRequest)
	body := decode(t, w)
	if body["code"] != titleTooLongCode || body["error"] != titleTooLongMessage {
		t.Fatalf("error de título largo al crear: %#v", body)
	}

	// Editar con 301 runas: 400 y sin mutar título ni estado.
	w = e.do(http.MethodPatch, "/groups/"+gid+"/todo/"+tid, admin, map[string]any{
		"title": over, "status": "done",
	})
	expect(t, w, http.StatusBadRequest)
	body = decode(t, w)
	if body["code"] != titleTooLongCode || body["error"] != titleTooLongMessage {
		t.Fatalf("error de título largo al editar: %#v", body)
	}
	list, err := e.todos.ListTodos(context.Background(), gid, admin, "", "")
	if err != nil {
		t.Fatal(err)
	}
	if len(list) != 1 || list[0].Task.Title != exact || list[0].Task.Status != "todo" {
		t.Fatalf("PATCH rechazado no debe mutar la tarea: %+v", list)
	}

	// Editar con exactamente 300 runas se acepta.
	w = e.do(http.MethodPatch, "/groups/"+gid+"/todo/"+tid, admin, map[string]any{
		"title": "  " + exact + "  ",
	})
	expect(t, w, http.StatusOK)
	if got := decode(t, w)["data"].(map[string]any)["title"]; got != exact {
		t.Fatalf("PATCH 300 runas: %#v", got)
	}

	// Título vacío o solo espacios: código/mensaje consistentes en crear y editar.
	for _, value := range []string{"", "   "} {
		w = e.do(http.MethodPost, "/groups/"+gid+"/todo", admin, map[string]any{
			"title": value,
		})
		expect(t, w, http.StatusBadRequest)
		body = decode(t, w)
		if body["code"] != invalidTitleCode || body["error"] != invalidTitleMessage {
			t.Fatalf("error de título vacío al crear (%q): %#v", value, body)
		}
		w = e.do(http.MethodPatch, "/groups/"+gid+"/todo/"+tid, admin, map[string]any{
			"title": value,
		})
		expect(t, w, http.StatusBadRequest)
		body = decode(t, w)
		if body["code"] != invalidTitleCode || body["error"] != invalidTitleMessage {
			t.Fatalf("error de título vacío al editar (%q): %#v", value, body)
		}
	}
}
