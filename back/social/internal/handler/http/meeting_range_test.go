package http

import (
	"net/http"
	"net/url"
	"testing"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/service"
)

// GET /groups/:id/meetings?from=&to= (5_4_1): reuniones del rango pedido,
// incluidas las pasadas, [from, to), en orden cronológico. Sin query el
// endpoint sigue devolviendo solo las futuras (ver TestMeetings_List_Unit).
func TestMeetings_ListRange_Unit(t *testing.T) {
	mStore := service.NewMemoryMeetingStore()
	e := newNotifEnv(nil, mStore)
	admin, member, stranger := uuid.NewString(), uuid.NewString(), uuid.NewString()
	gid := uuid.NewString()
	mStore.AddGroup(gid, admin, member)
	for title, at := range map[string]string{
		"Fin de mes anterior":  "2026-10-31T23:59:59Z",
		"Inicio de mes":        "2026-11-01T00:00:00Z",
		"Mitad de mes":         "2026-11-15T15:00:00Z",
		"Primero del mes sgte": "2026-12-01T00:00:00Z",
	} {
		expect(t, doMartinReq(e.router, http.MethodPost, "/groups/"+gid+"/meetings", admin, map[string]any{
			"title": title, "scheduled_at": at,
		}), http.StatusCreated)
	}

	path := func(from, to string) string {
		q := url.Values{}
		if from != "" {
			q.Set("from", from)
		}
		if to != "" {
			q.Set("to", to)
		}
		return "/groups/" + gid + "/meetings?" + q.Encode()
	}

	// Noviembre completo (pasado respecto de hoy): from incluido, to excluido.
	w := doMartinReq(e.router, http.MethodGet, path("2026-11-01T00:00:00Z", "2026-12-01T00:00:00Z"), member, nil)
	expect(t, w, http.StatusOK)
	list, _ := decode(t, w)["data"].([]any)
	if len(list) != 2 ||
		list[0].(map[string]any)["title"] != "Inicio de mes" ||
		list[1].(map[string]any)["title"] != "Mitad de mes" {
		t.Fatalf("esperaba inicio y mitad de noviembre en orden, got %s", w.Body.String())
	}
	if list[1].(map[string]any)["scheduled_at"] != "2026-11-15T15:00:00Z" {
		t.Fatalf("scheduled_at en UTC RFC3339: %s", w.Body.String())
	}

	// Offset de Chile: 2026-11-01T00:00-03:00 = 03:00Z, deja fuera "Inicio de mes".
	w = doMartinReq(e.router, http.MethodGet, path("2026-11-01T00:00:00-03:00", "2026-12-01T00:00:00-03:00"), member, nil)
	expect(t, w, http.StatusOK)
	list, _ = decode(t, w)["data"].([]any)
	if len(list) != 2 || list[1].(map[string]any)["title"] != "Primero del mes sgte" {
		t.Fatalf("el rango respeta el offset: %s", w.Body.String())
	}

	for name, p := range map[string]string{
		"solo from":      path("2026-11-01T00:00:00Z", ""),
		"solo to":        path("", "2026-12-01T00:00:00Z"),
		"from mal":       path("2026-11-01", "2026-12-01T00:00:00Z"),
		"to mal":         path("2026-11-01T00:00:00Z", "mañana"),
		"from >= to":     path("2026-12-01T00:00:00Z", "2026-11-01T00:00:00Z"),
		"rango iguales":  path("2026-11-01T00:00:00Z", "2026-11-01T00:00:00Z"),
		"más de 62 días": path("2026-01-01T00:00:00Z", "2026-03-05T00:00:00Z"),
	} {
		t.Run(name, func(t *testing.T) {
			w := doMartinReq(e.router, http.MethodGet, p, member, nil)
			expect(t, w, http.StatusBadRequest)
			if code, _ := decode(t, w)["code"].(string); code != "invalid_range" {
				t.Fatalf("code invalid_range esperado: %s", w.Body.String())
			}
		})
	}

	// Mismas reglas de acceso que sin rango.
	nov := path("2026-11-01T00:00:00Z", "2026-12-01T00:00:00Z")
	expect(t, doMartinReq(e.router, http.MethodGet, nov, stranger, nil), http.StatusForbidden)
	expect(t, doMartinReq(e.router, http.MethodGet, nov, "", nil), http.StatusUnauthorized)
	expect(t, doMartinReq(e.router, http.MethodGet, "/groups/"+uuid.NewString()+"/meetings?from=2026-11-01T00:00:00Z&to=2026-12-01T00:00:00Z", member, nil), http.StatusNotFound)
}
