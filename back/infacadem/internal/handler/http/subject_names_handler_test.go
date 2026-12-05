package http

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/service"
)

type stubNameSource struct{ err error }

func (s stubNameSource) ListCatalogNames(context.Context) ([]string, error) {
	return []string{"Cálculo II", "Álgebra Lineal"}, s.err
}

func (s stubNameSource) ListFrequentSubjectNames(context.Context, int, int) ([]string, error) {
	return nil, nil
}

func newSubjectNamesEngine(src service.SubjectNameSource) *gin.Engine {
	mw := middleware.NewAuthMiddleware(&middleware.SimpleHS256Validator{
		Secret:   []byte(testSecret),
		Issuer:   middleware.TokenIssuer,
		Audience: middleware.TokenAudience,
	})
	r := gin.New()
	g := r.Group("")
	g.Use(mw.RequireAuth())
	g.GET("/subject-names/suggest", NewSubjectNamesHandler(service.NewSubjectNameService(src, nil)).Suggest)
	return r
}

func TestSubjectNamesSuggestHTTP(t *testing.T) {
	r := newSubjectNamesEngine(stubNameSource{})
	tok := mintToken(t, testUserA, testSecret, time.Hour)

	req := httptest.NewRequest(http.MethodGet, "/subject-names/suggest?q=calculo%202", nil)
	req.Header.Set("Authorization", "Bearer "+tok)
	w := httptest.NewRecorder()
	r.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("status %d body %s", w.Code, w.Body.String())
	}
	var out struct {
		Normalized  string `json:"normalized"`
		Recommended *struct {
			Name   string `json:"name"`
			Source string `json:"source"`
		} `json:"recommended"`
		Similar     []any `json:"similar"`
		AIAvailable bool  `json:"ai_available"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
		t.Fatal(err)
	}
	if out.Normalized != "calculo 2" || out.Recommended == nil || out.Recommended.Name != "Cálculo II" || out.Similar == nil || out.AIAvailable {
		t.Fatalf("respuesta inesperada: %s", w.Body.String())
	}

	// Sin token: 401.
	w = httptest.NewRecorder()
	r.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/subject-names/suggest?q=x", nil))
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("sin token = %d", w.Code)
	}
}

func TestSubjectNamesSuggestHTTPStorageError(t *testing.T) {
	r := newSubjectNamesEngine(stubNameSource{err: errors.New("db down")})
	req := httptest.NewRequest(http.MethodGet, "/subject-names/suggest?q=calculo", nil)
	req.Header.Set("Authorization", "Bearer "+mintToken(t, testUserA, testSecret, time.Hour))
	w := httptest.NewRecorder()
	r.ServeHTTP(w, req)
	if w.Code != http.StatusInternalServerError {
		t.Fatalf("status %d", w.Code)
	}
}
