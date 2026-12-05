package http

import (
	"net/http"
	"net/url"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/service"
)

// Contrato de GET /groups/:id/meetings (3_5_14 + 5_4_1):
//   - sin query: próximas (scheduled_at >= now), sin límite.
//   - solo from: desde from, sin límite (vista mensual de Development:
//     listMeetings(from:) envía from.toUtc().toIso8601String()).
//   - from y to: [from, to), máximo 62 días, incluidas las pasadas.
//   - solo to: 400 invalid_range.
func TestMeetings_ListRange_Unit(t *testing.T) {
	mStore := service.NewMemoryMeetingStore()
	e := newNotifEnv(nil, mStore)
	admin, member, stranger := uuid.NewString(), uuid.NewString(), uuid.NewString()
	gid := uuid.NewString()
	mStore.AddGroup(gid, admin, member)
	future := time.Now().Add(48 * time.Hour).UTC().Truncate(time.Second)
	for title, at := range map[string]string{
		"Fin de mes anterior":  "2026-10-31T23:59:59Z",
		"Inicio de mes":        "2026-11-01T00:00:00Z",
		"Mitad de mes":         "2026-11-15T15:00:00Z",
		"Primero del mes sgte": "2026-12-01T00:00:00Z",
		"Futura":               future.Format(time.RFC3339),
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
	titles := func(t *testing.T, p string) []string {
		t.Helper()
		w := doMartinReq(e.router, http.MethodGet, p, member, nil)
		expect(t, w, http.StatusOK)
		list, _ := decode(t, w)["data"].([]any)
		out := make([]string, 0, len(list))
		for _, it := range list {
			out = append(out, it.(map[string]any)["title"].(string))
		}
		return out
	}
	same := func(got []string, want ...string) bool {
		if len(got) != len(want) {
			return false
		}
		for i := range want {
			if got[i] != want[i] {
				return false
			}
		}
		return true
	}

	// 1 y 9. from y to: reuniones del rango (pasadas incluidas), [from, to),
	// en orden cronológico y con scheduled_at en UTC RFC3339.
	t.Run("from y to", func(t *testing.T) {
		got := titles(t, path("2026-11-01T00:00:00Z", "2026-12-01T00:00:00Z"))
		if !same(got, "Inicio de mes", "Mitad de mes") {
			t.Fatalf("noviembre: %v", got)
		}
		// Offset de Chile: 2026-11-01T00:00-03:00 = 03:00Z.
		got = titles(t, path("2026-11-01T00:00:00-03:00", "2026-12-01T00:00:00-03:00"))
		if !same(got, "Mitad de mes", "Primero del mes sgte") {
			t.Fatalf("noviembre en hora de Chile: %v", got)
		}
		w := doMartinReq(e.router, http.MethodGet, path("2026-11-15T00:00:00Z", "2026-11-16T00:00:00Z"), member, nil)
		list, _ := decode(t, w)["data"].([]any)
		if len(list) != 1 || list[0].(map[string]any)["scheduled_at"] != "2026-11-15T15:00:00Z" {
			t.Fatalf("forma de la respuesta: %s", w.Body.String())
		}
	})

	// 2 y 10. Solo from: desde from y sin límite superior, con el formato
	// exacto del front de Development (milisegundos y Z).
	t.Run("solo from sin límite superior", func(t *testing.T) {
		got := titles(t, path("2026-11-15T00:00:00.000Z", ""))
		if !same(got, "Mitad de mes", "Primero del mes sgte", "Futura") {
			t.Fatalf("desde el 15-nov: %v", got)
		}
		got = titles(t, path("2026-11-01T03:00:00.000Z", ""))
		if !same(got, "Mitad de mes", "Primero del mes sgte", "Futura") {
			t.Fatalf("desde la medianoche de Chile en UTC: %v", got)
		}
	})

	// 4. Ninguno: comportamiento original (solo futuras).
	t.Run("sin parámetros", func(t *testing.T) {
		if got := titles(t, "/groups/"+gid+"/meetings"); !same(got, "Futura") {
			t.Fatalf("sin query solo próximas: %v", got)
		}
	})

	// 3, 5 y 6. Errores de validación.
	for name, tc := range map[string]struct{ path, code string }{
		"solo to":              {path("", "2026-12-01T00:00:00Z"), "invalid_range"},
		"from inválido":        {path("2026-11-01", ""), "invalid_from"},
		"from inválido con to": {path("ayer", "2026-12-01T00:00:00Z"), "invalid_from"},
		"to inválido":          {path("2026-11-01T00:00:00Z", "mañana"), "invalid_to"},
		"from >= to":           {path("2026-12-01T00:00:00Z", "2026-11-01T00:00:00Z"), "invalid_range"},
		"rango vacío":          {path("2026-11-01T00:00:00Z", "2026-11-01T00:00:00Z"), "invalid_range"},
		"más de 62 días":       {path("2026-01-01T00:00:00Z", "2026-03-05T00:00:00Z"), "invalid_range"},
	} {
		t.Run(name, func(t *testing.T) {
			w := doMartinReq(e.router, http.MethodGet, tc.path, member, nil)
			expect(t, w, http.StatusBadRequest)
			if code, _ := decode(t, w)["code"].(string); code != tc.code {
				t.Fatalf("code %q, want %q: %s", code, tc.code, w.Body.String())
			}
		})
	}
	// 62 días exactos sí se aceptan.
	if got := titles(t, path("2026-10-01T00:00:00Z", "2026-12-02T00:00:00Z")); len(got) != 4 {
		t.Fatalf("62 días exactos: %v", got)
	}

	// 7 y 8. Autorización: mismas reglas en todos los modos.
	for _, p := range []string{path("2026-11-01T00:00:00Z", "2026-12-01T00:00:00Z"), path("2026-11-01T00:00:00Z", ""), "/groups/" + gid + "/meetings"} {
		expect(t, doMartinReq(e.router, http.MethodGet, p, stranger, nil), http.StatusForbidden)
		expect(t, doMartinReq(e.router, http.MethodGet, p, "", nil), http.StatusUnauthorized)
	}
	ghost := "/groups/" + uuid.NewString() + "/meetings"
	expect(t, doMartinReq(e.router, http.MethodGet, ghost+"?from=2026-11-01T00:00:00Z&to=2026-12-01T00:00:00Z", member, nil), http.StatusNotFound)
	expect(t, doMartinReq(e.router, http.MethodGet, ghost+"?from=2026-11-01T00:00:00Z", member, nil), http.StatusNotFound)
}
