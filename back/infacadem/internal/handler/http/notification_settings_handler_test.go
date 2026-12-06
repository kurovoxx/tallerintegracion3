package http

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/service"
)

// memNotificationSettings imita el repositorio: sin entrada = por defecto.
type memNotificationSettings struct{ rows map[string]bool }

func (m *memNotificationSettings) Get(_ context.Context, userID string) (model.NotificationSettings, error) {
	if v, ok := m.rows[userID]; ok {
		return model.NotificationSettings{EvaluationEmailReminders: v}, nil
	}
	return model.DefaultNotificationSettings(), nil
}

func (m *memNotificationSettings) SetEvaluationEmailReminders(_ context.Context, userID string, enabled bool) (model.NotificationSettings, error) {
	m.rows[userID] = enabled
	return model.NotificationSettings{EvaluationEmailReminders: enabled}, nil
}

func newNotificationSettingsEngine(store service.NotificationSettingsStore) *gin.Engine {
	mw := middleware.NewAuthMiddleware(&middleware.SimpleHS256Validator{
		Secret:   []byte(testSecret),
		Issuer:   middleware.TokenIssuer,
		Audience: middleware.TokenAudience,
	})
	h := NewNotificationSettingsHandler(service.NewNotificationSettingsService(store))
	r := gin.New()
	g := r.Group("")
	g.Use(mw.RequireAuth())
	g.GET("/notification-settings/me", h.Get)
	g.PATCH("/notification-settings/me", h.Update)
	return r
}

func doNotificationSettings(t *testing.T, r *gin.Engine, method, body, tok string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, "/notification-settings/me", strings.NewReader(body))
	if tok != "" {
		req.Header.Set("Authorization", "Bearer "+tok)
	}
	req.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	r.ServeHTTP(w, req)
	return w
}

func decodeSettings(t *testing.T, w *httptest.ResponseRecorder) bool {
	t.Helper()
	var out struct {
		EvaluationEmailReminders *bool `json:"evaluation_email_reminders"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil || out.EvaluationEmailReminders == nil {
		t.Fatalf("respuesta inválida: %s (%v)", w.Body.String(), err)
	}
	return *out.EvaluationEmailReminders
}

// Por defecto activado; PATCH lo cambia solo para el dueño del token.
func TestNotificationSettingsHTTP_DefaultYCambio(t *testing.T) {
	store := &memNotificationSettings{rows: map[string]bool{}}
	r := newNotificationSettingsEngine(store)
	tokA := mintToken(t, testUserA, testSecret, time.Hour)
	tokB := mintToken(t, testUserB, testSecret, time.Hour)

	w := doNotificationSettings(t, r, http.MethodGet, "", tokA)
	if w.Code != http.StatusOK || !decodeSettings(t, w) {
		t.Fatalf("default debe ser 200 true: %d %s", w.Code, w.Body.String())
	}
	w = doNotificationSettings(t, r, http.MethodPatch, `{"evaluation_email_reminders":false}`, tokA)
	if w.Code != http.StatusOK || decodeSettings(t, w) {
		t.Fatalf("PATCH false: %d %s", w.Code, w.Body.String())
	}
	w = doNotificationSettings(t, r, http.MethodGet, "", tokA)
	if decodeSettings(t, w) {
		t.Fatal("A debe quedar desactivado")
	}
	w = doNotificationSettings(t, r, http.MethodGet, "", tokB)
	if !decodeSettings(t, w) {
		t.Fatal("B no debe verse afectado por el cambio de A")
	}
	w = doNotificationSettings(t, r, http.MethodPatch, `{"evaluation_email_reminders":true}`, tokA)
	if w.Code != http.StatusOK || !decodeSettings(t, w) {
		t.Fatalf("PATCH true: %d %s", w.Code, w.Body.String())
	}
}

func TestNotificationSettingsHTTP_Errores(t *testing.T) {
	r := newNotificationSettingsEngine(&memNotificationSettings{rows: map[string]bool{}})
	tok := mintToken(t, testUserA, testSecret, time.Hour)
	cases := []struct {
		name, method, body string
		tok                string
		want               int
	}{
		{"sin token", http.MethodGet, "", "", http.StatusUnauthorized},
		{"body vacío", http.MethodPatch, `{}`, tok, http.StatusBadRequest},
		{"tipo inválido", http.MethodPatch, `{"evaluation_email_reminders":"si"}`, tok, http.StatusBadRequest},
		{"json roto", http.MethodPatch, `{`, tok, http.StatusBadRequest},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			w := doNotificationSettings(t, r, tc.method, tc.body, tc.tok)
			if w.Code != tc.want {
				t.Fatalf("status %d, want %d: %s", w.Code, tc.want, w.Body.String())
			}
		})
	}
}
