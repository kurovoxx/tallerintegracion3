package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/config"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/drive"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/service"
)

// Usa el router productivo: detecta endpoints omitidos del inventario y rutas
// accidentalmente públicas, sin depender de routers recreados en los tests.
func TestHTTPRouterContract(t *testing.T) {
	gin.SetMode(gin.TestMode)
	auth := middleware.NewAuthMiddleware(&middleware.SimpleHS256Validator{Secret: []byte("router-test")})
	svc := service.NewNoteService(service.NewMemoryNoteStore(), service.NewMemoryAttachmentStore(), service.NewMemorySavedStore(), service.NewMemoryLikeStore(), service.NewMemorySharedStore(), drive.NewMockClient(), service.NewMemorySocialResolver())
	svc.SetPublicSnapshotStore(service.NewMemoryPublicSnapshotStore())
	r := newHTTPRouter(svc, nil, &config.Config{StorageMode: "mock"}, auth)
	expected := map[string]bool{
		"GET /health": true, "GET /health/drive": true,
		"POST /notes": false, "GET /notes/me": false, "GET /notes/saved": false, "GET /notes/public": false,
		"DELETE /notes/:id/save": false, "GET /notes/:id/stats": false,
		"POST /notes/:id/ai/ask":                             false,
		"GET /notes/:id/ai/conversations":                    false,
		"POST /notes/:id/ai/conversations":                   false,
		"GET /notes/:id/ai/conversations/:conversationId":    false,
		"GET /notes/:id/ai/quota":                            false,
		"POST /notes/:id/ai/attachments/preview":             false,
		"GET /notes/:id/ai/attachments/status":               false,
		"GET /notes/ai/attachment-consent":                   false,
		"PUT /notes/ai/attachment-consent":                   false,
		"DELETE /notes/ai/attachment-consent":                false,
		"DELETE /notes/:id/ai/conversations/:conversationId": false,
		"POST /notes/unshare-all":                            false, "POST /notes/reconcile": false,
		"POST /notes/upload": false, "GET /notes/:id/access": false,
		"POST /notes/:id/attachments":                      false,
		"GET /notes/:id/attachments/:attachmentId/content": false,
		"DELETE /notes/:id/attachments/:attachmentId":      false,
		"POST /notes/:id/save":                             false, "POST /notes/:id/copy": false,
		"POST /notes/:id/like": false, "DELETE /notes/:id/like": false,
		"POST /notes/:id/share": false, "POST /notes/:id/share-link": false, "PATCH /notes/:id": false,
		"DELETE /notes/:id": false, "GET /notes/:id": false,
		"DELETE /notes/shared/:sharedNoteId": false, "GET /groups/:id/notes": false,
		"GET /public-users/:public_id/notes": false,
		"GET /public/notes/:token":           true,
		"OPTIONS /public/notes/:token":       true,
	}
	if len(r.Routes()) != len(expected) {
		t.Fatalf("rutas=%d, contrato=%d", len(r.Routes()), len(expected))
	}
	for _, route := range r.Routes() {
		key := route.Method + " " + route.Path
		public, exists := expected[key]
		if !exists {
			t.Fatalf("ruta sin contrato: %s", key)
		}
		t.Run(key, func(t *testing.T) {
			path := strings.NewReplacer(":attachmentId", "33333333-3333-4333-8333-333333333333", ":sharedNoteId", "44444444-4444-4444-8444-444444444444", ":conversationId", "55555555-5555-4555-8555-555555555555", ":id", "11111111-1111-4111-8111-111111111111", ":token", strings.Repeat("a", 43)).Replace(route.Path)
			w := httptest.NewRecorder()
			r.ServeHTTP(w, httptest.NewRequest(route.Method, path, nil))
			want := 401
			if public {
				want = 200
			}
			if route.Path == "/public/notes/:token" {
				want = 404
				if route.Method == "OPTIONS" {
					want = 204
				}
			}
			if w.Code != want {
				t.Fatalf("status=%d, want=%d body=%s", w.Code, want, w.Body.String())
			}
			if route.Path == "/health" && !strings.Contains(w.Body.String(), `"service":"notes-service"`) {
				t.Fatal(w.Body.String())
			}
			if route.Path == "/health/drive" && w.Body.String() != `{"storage_mode":"mock"}` {
				t.Fatal(w.Body.String())
			}
		})
	}
}

func TestHTTPRouterFlashcardPublicRoutes(t *testing.T) {
	gin.SetMode(gin.TestMode)
	auth := middleware.NewAuthMiddleware(&middleware.SimpleHS256Validator{Secret: []byte("router-test")})
	svc := service.NewNoteService(service.NewMemoryNoteStore(), service.NewMemoryAttachmentStore(), service.NewMemorySavedStore(), service.NewMemoryLikeStore(), service.NewMemorySharedStore(), drive.NewMockClient(), service.NewMemorySocialResolver())

	store := service.NewMemoryPublicStudySnapshotStore()
	token := strings.Repeat("b", 43)
	if err := store.Create(context.Background(), &model.PublicFlashcardSnapshot{
		Token:     token,
		Title:     "Mazo público",
		Cards:     []model.PublicFlashcardCard{{FrontContent: "Pregunta", BackContent: "Respuesta"}},
		CreatedAt: time.Now().UTC(),
	}); err != nil {
		t.Fatal(err)
	}
	study := service.NewStudyService(nil, nil)
	study.SetPublicSnapshotStore(store)
	r := newHTTPRouter(svc, study, &config.Config{StorageMode: "mock"}, auth)

	w := httptest.NewRecorder()
	r.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/public/flashcards/"+token, nil))
	if w.Code != http.StatusOK {
		t.Fatalf("GET público status=%d body=%s", w.Code, w.Body.String())
	}
	body := w.Body.String()
	if !strings.Contains(body, "Mazo público") || !strings.Contains(body, "Pregunta") || strings.Contains(body, token) {
		t.Fatalf("snapshot público inesperado: %s", body)
	}

	w = httptest.NewRecorder()
	r.ServeHTTP(w, httptest.NewRequest(http.MethodOptions, "/public/flashcards/"+token, nil))
	if w.Code != http.StatusNoContent {
		t.Fatalf("OPTIONS público status=%d", w.Code)
	}

	w = httptest.NewRecorder()
	r.ServeHTTP(w, httptest.NewRequest(http.MethodPost, "/study/sets/11111111-1111-4111-8111-111111111111/share-link", nil))
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("POST share-link sin auth status=%d", w.Code)
	}
}
