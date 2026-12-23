package http

import (
	"net/http"
	"strings"
	"testing"

	"github.com/google/uuid"
)

func TestTaskDescriptionRoutes_Contract(t *testing.T) {
	e := newTasksEnv()
	admin, member := uuid.NewString(), uuid.NewString()
	gid := uuid.NewString()
	e.tStore.AddGroup(gid, admin, member)
	e.sStore.AddGroup(gid, admin, member)

	// Kanban: crear con descripción, editar otro campo conserva, PATCH vacío limpia.
	w := e.do(http.MethodPost, "/groups/"+gid+"/todo", admin, map[string]any{
		"title": "Kanban T1", "description": "  Detalle kanban  ",
	})
	expect(t, w, http.StatusCreated)
	data := decode(t, w)["data"].(map[string]any)
	tid := data["id"].(string)
	if data["description"] != "Detalle kanban" {
		t.Fatalf("descripción en POST todo: %#v", data["description"])
	}
	w = e.do(http.MethodPatch, "/groups/"+gid+"/todo/"+tid, admin, map[string]any{"status": "done"})
	expect(t, w, http.StatusOK)
	data = decode(t, w)["data"].(map[string]any)
	if data["description"] != "Detalle kanban" {
		t.Fatalf("PATCH parcial debe conservar descripción: %#v", data["description"])
	}
	w = e.do(http.MethodPatch, "/groups/"+gid+"/todo/"+tid, admin, map[string]any{"description": ""})
	expect(t, w, http.StatusOK)
	data = decode(t, w)["data"].(map[string]any)
	if v, ok := data["description"]; !ok || v != nil {
		t.Fatalf("descripción vacía debe devolver null: %#v", data)
	}
	expect(t, e.do(http.MethodPost, "/groups/"+gid+"/todo", admin, map[string]any{
		"title": "Larga", "description": strings.Repeat("x", 401),
	}), http.StatusBadRequest)

	// Sprint: crear con descripción, editar otro campo conserva, limpiar.
	w = e.do(http.MethodPost, "/groups/"+gid+"/sprint-sheet", admin, map[string]any{
		"title": "Sprint T1", "assigned_to": member, "description": "  Detalle sprint  ",
	})
	expect(t, w, http.StatusCreated)
	data = decode(t, w)["data"].(map[string]any)
	sid := data["id"].(string)
	if data["description"] != "Detalle sprint" {
		t.Fatalf("descripción en POST sprint: %#v", data["description"])
	}
	w = e.do(http.MethodPatch, "/groups/"+gid+"/sprint-sheet/"+sid, admin, map[string]any{"title": "Renombrada"})
	expect(t, w, http.StatusOK)
	data = decode(t, w)["data"].(map[string]any)
	if data["description"] != "Detalle sprint" {
		t.Fatalf("PATCH parcial sprint debe conservar descripción: %#v", data["description"])
	}
	w = e.do(http.MethodPatch, "/groups/"+gid+"/sprint-sheet/"+sid, admin, map[string]any{"description": "Nueva"})
	expect(t, w, http.StatusOK)
	if got := decode(t, w)["data"].(map[string]any)["description"]; got != "Nueva" {
		t.Fatalf("PATCH descripción sprint: %#v", got)
	}
	w = e.do(http.MethodPatch, "/groups/"+gid+"/sprint-sheet/"+sid, admin, map[string]any{"description": ""})
	expect(t, w, http.StatusOK)
	if v := decode(t, w)["data"].(map[string]any)["description"]; v != nil {
		t.Fatalf("limpiar descripción sprint debe devolver null: %#v", v)
	}
	expect(t, e.do(http.MethodPost, "/groups/"+gid+"/sprint-sheet", admin, map[string]any{
		"title": "Larga", "assigned_to": member, "description": strings.Repeat("x", 401),
	}), http.StatusBadRequest)
}
