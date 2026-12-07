package httpHandler

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/golang-jwt/jwt/v5"
	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/service"
)

const (
	testSecret      = "secreto-de-prueba"
	testInternalKey = "clave-interna-de-prueba"
)

// fakeAI cuenta llamadas y devuelve un error configurable.
type fakeAI struct {
	service.MockAIService
	calls int32
	err   error
	last  service.PreparedNoteTutor
}

func (f *fakeAI) NoteTutor(ctx context.Context, p service.PreparedNoteTutor) (model.NoteTutorResponse, error) {
	atomic.AddInt32(&f.calls, 1)
	f.last = p
	if f.err != nil {
		return model.NoteTutorResponse{}, f.err
	}
	return f.MockAIService.NoteTutor(ctx, p)
}

func token(t *testing.T, userID string) string {
	t.Helper()
	claims := middleware.ClaimsPersonalizadas{UserID: userID, RegisteredClaims: jwt.RegisteredClaims{
		Issuer: "apuntes-auth", Audience: jwt.ClaimStrings{"apuntes-client"},
		ExpiresAt: jwt.NewNumericDate(time.Now().Add(time.Hour)),
	}}
	s, err := jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString([]byte(testSecret))
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func tutorRouter(svc service.AIService, limit int) (*gin.Engine, *service.RateLimiter, *service.RateLimiter) {
	gin.SetMode(gin.TestMode)
	auth := middleware.NewAuthMiddleware(&middleware.SimpleHS256Validator{Secret: []byte(testSecret), Issuer: "apuntes-auth", Audience: "apuntes-client"})
	pdfLimiter := service.NewRateLimiter(5)
	tutorLimiter := service.NewRateLimiter(limit)
	r := gin.New()
	g := r.Group("/ai")
	g.Use(auth.RequireAuth())
	g.POST("/pdf-to-markdown", NewPDFHandler(svc, auth, pdfLimiter).ConvertPDFToMarkdown)
	g.POST("/note-tutor", NewNoteTutorHandler(svc, tutorLimiter, service.DefaultNoteTutorLimits(), testInternalKey).Ask)
	return r, tutorLimiter, pdfLimiter
}

func ask(r *gin.Engine, tok, key string, body any) *httptest.ResponseRecorder {
	raw, _ := json.Marshal(body)
	req := httptest.NewRequest(http.MethodPost, "/ai/note-tutor", bytes.NewReader(raw))
	req.Header.Set("Content-Type", "application/json")
	if tok != "" {
		req.Header.Set("Authorization", "Bearer "+tok)
	}
	if key != "" {
		req.Header.Set("X-Internal-Key", key)
	}
	w := httptest.NewRecorder()
	r.ServeHTTP(w, req)
	return w
}

func validBody() model.NoteTutorRequest {
	return model.NoteTutorRequest{NoteID: "n1", NoteTitle: "Integrales", NoteContent: "La integral definida calcula áreas.", Question: "¿Qué calcula la integral definida?"}
}

func errCode(t *testing.T, w *httptest.ResponseRecorder) string {
	t.Helper()
	var body struct {
		Error struct {
			Code string `json:"code"`
		} `json:"error"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &body)
	return body.Error.Code
}

func TestNoteTutor_AutenticacionYClaveInterna(t *testing.T) {
	ai := &fakeAI{}
	r, _, _ := tutorRouter(ai, 20)
	if w := ask(r, "", testInternalKey, validBody()); w.Code != http.StatusUnauthorized {
		t.Fatalf("sin JWT: %d", w.Code)
	}
	if w := ask(r, token(t, "u1"), "", validBody()); w.Code != http.StatusForbidden {
		t.Fatalf("sin clave interna: %d", w.Code)
	}
	if w := ask(r, token(t, "u1"), "otra", validBody()); w.Code != http.StatusForbidden {
		t.Fatalf("clave interna incorrecta: %d", w.Code)
	}
	if ai.calls != 0 {
		t.Fatalf("no debe llamar al proveedor sin autorización: %d", ai.calls)
	}
	w := ask(r, token(t, "u1"), testInternalKey, validBody())
	if w.Code != http.StatusOK {
		t.Fatalf("válida: %d %s", w.Code, w.Body.String())
	}
	var resp model.NoteTutorResponse
	_ = json.Unmarshal(w.Body.Bytes(), &resp)
	if resp.Provider != "mock" || resp.Remaining != 19 || resp.Answer == "" {
		t.Fatalf("respuesta inesperada %+v", resp)
	}
}

func TestNoteTutor_ValidacionesNoConsumenCupo(t *testing.T) {
	ai := &fakeAI{}
	r, limiter, _ := tutorRouter(ai, 20)
	tok := token(t, "u1")
	b := validBody()
	b.Question = " "
	if w := ask(r, tok, testInternalKey, b); w.Code != http.StatusBadRequest || errCode(t, w) != "question_required" {
		t.Fatalf("vacía: %d %s", w.Code, w.Body.String())
	}
	b.Question = strings.Repeat("x", 2001)
	if w := ask(r, tok, testInternalKey, b); w.Code != http.StatusBadRequest || errCode(t, w) != "question_too_long" {
		t.Fatalf("larga: %d %s", w.Code, w.Body.String())
	}
	req := httptest.NewRequest(http.MethodPost, "/ai/note-tutor", strings.NewReader("{no json"))
	req.Header.Set("Authorization", "Bearer "+tok)
	req.Header.Set("X-Internal-Key", testInternalKey)
	w := httptest.NewRecorder()
	r.ServeHTTP(w, req)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("json inválido: %d", w.Code)
	}
	if limiter.Remaining("u1") != 20 || ai.calls != 0 {
		t.Fatalf("las peticiones inválidas no deben consumir cupo ni llamar al proveedor")
	}
}

// Cuotas individuales: el cupo es por user_id del JWT; agotar el de un
// usuario no afecta a otro ni al limitador de PDF→Markdown.
func TestNoteTutor_CuotaIndividualPorUsuario(t *testing.T) {
	ai := &fakeAI{}
	r, tutorLimiter, pdfLimiter := tutorRouter(ai, 20)
	a, b := token(t, "usuario-a"), token(t, "usuario-b")
	for i := 0; i < 20; i++ {
		if w := ask(r, a, testInternalKey, validBody()); w.Code != http.StatusOK {
			t.Fatalf("pregunta %d de A: %d", i+1, w.Code)
		}
	}
	w := ask(r, a, testInternalKey, validBody())
	if w.Code != http.StatusTooManyRequests || errCode(t, w) != "rate_limit_exceeded" || w.Header().Get("Retry-After") == "" {
		t.Fatalf("la 21ª de A debe dar 429 con Retry-After: %d %s", w.Code, w.Body.String())
	}
	if ai.calls != 20 {
		t.Fatalf("la pregunta rechazada no debe llegar al proveedor: %d", ai.calls)
	}
	// B conserva su cupo completo.
	w = ask(r, b, testInternalKey, validBody())
	var resp model.NoteTutorResponse
	_ = json.Unmarshal(w.Body.Bytes(), &resp)
	if w.Code != http.StatusOK || resp.Remaining != 19 {
		t.Fatalf("B debe tener su propio cupo: %d remaining=%d", w.Code, resp.Remaining)
	}
	// El cupo de PDF→Markdown de A está intacto.
	if pdfLimiter.Remaining("usuario-a") != 5 {
		t.Fatalf("el tutor no debe consumir el cupo de PDF")
	}
	if tutorLimiter.RetryAfter("usuario-a") <= 0 || tutorLimiter.RetryAfter("usuario-b") != 0 {
		t.Fatal("RetryAfter inconsistente")
	}
	// La identidad sale del JWT: un user_id en el cuerpo no cambia nada.
	raw := fmt.Sprintf(`{"user_id":"usuario-b","note_content":"x","question":"hola"}`)
	req := httptest.NewRequest(http.MethodPost, "/ai/note-tutor", strings.NewReader(raw))
	req.Header.Set("Authorization", "Bearer "+a)
	req.Header.Set("X-Internal-Key", testInternalKey)
	w = httptest.NewRecorder()
	r.ServeHTTP(w, req)
	if w.Code != http.StatusTooManyRequests {
		t.Fatalf("A sigue limitado aunque el cuerpo diga otro usuario: %d", w.Code)
	}
}

func TestNoteTutor_TraduccionDeErrores(t *testing.T) {
	cases := []struct {
		err    error
		status int
		code   string
	}{
		{fmt.Errorf("%w: x", service.ErrTutorTimeout), http.StatusGatewayTimeout, "ai_timeout"},
		{fmt.Errorf("%w: Gemini 503", service.ErrTutorUnavailable), http.StatusServiceUnavailable, "ai_unavailable"},
		{fmt.Errorf("%w: bloqueada", service.ErrTutorProvider), http.StatusBadGateway, "ai_provider_error"},
	}
	for _, tc := range cases {
		ai := &fakeAI{err: tc.err}
		r, _, _ := tutorRouter(ai, 20)
		w := ask(r, token(t, "u"), testInternalKey, validBody())
		if w.Code != tc.status || errCode(t, w) != tc.code {
			t.Fatalf("%v: %d %s", tc.err, w.Code, w.Body.String())
		}
		if strings.Contains(w.Body.String(), "Gemini 503") || strings.Contains(w.Body.String(), "bloqueada") {
			t.Fatalf("no debe exponer detalles internos: %s", w.Body.String())
		}
	}
}

func TestNoteTutor_HistorialYRecorteLleganNormalizados(t *testing.T) {
	ai := &fakeAI{}
	r, _, _ := tutorRouter(ai, 20)
	b := validBody()
	b.NoteContent = strings.Repeat("a", 50000)
	b.History = []model.NoteTutorTurn{{Role: "user", Content: "p"}, {Role: "assistant", Content: "r"}, {Role: "user", Content: "sin respuesta"}}
	if w := ask(r, token(t, "u"), testInternalKey, b); w.Code != http.StatusOK {
		t.Fatalf("%d %s", w.Code, w.Body.String())
	}
	if !ai.last.ContextTruncated || ai.last.ContextChars > 40000 || ai.last.HistoryTurns() != 1 {
		t.Fatalf("preparación inesperada: truncado=%v chars=%d turnos=%d", ai.last.ContextTruncated, ai.last.ContextChars, ai.last.HistoryTurns())
	}
}
