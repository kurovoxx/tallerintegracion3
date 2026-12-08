package http

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/gin-gonic/gin"
	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/aitutor"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/drive"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/service"
)

// Tutor de IA con historial persistente (5_4_3). La IA es siempre un doble
// de prueba: ninguna prueba llama a Gemini.

// fakeTutorAI registra cada llamada al servicio de IA.
type fakeTutorAI struct {
	mu    sync.Mutex
	calls []aitutor.Request
	auths []string
	ctxs  []context.Context
	err   error
	// block, si no es nil, retiene la respuesta hasta que se cierre.
	block   chan struct{}
	started chan struct{}
	// Cuota simulada (GET /ai/note-tutor/quota).
	quota      *aitutor.Quota
	quotaErr   error
	quotaAuths []string
}

func (f *fakeTutorAI) Quota(_ context.Context, auth string) (*aitutor.Quota, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.quotaAuths = append(f.quotaAuths, auth)
	if f.quotaErr != nil {
		return nil, f.quotaErr
	}
	if f.quota != nil {
		q := *f.quota
		return &q, nil
	}
	return &aitutor.Quota{Limit: 20, Remaining: 20, WindowSeconds: 3600}, nil
}

func (f *fakeTutorAI) Ask(ctx context.Context, auth string, req aitutor.Request) (*aitutor.Response, error) {
	f.mu.Lock()
	f.calls = append(f.calls, req)
	f.auths = append(f.auths, auth)
	f.ctxs = append(f.ctxs, ctx)
	block, started, err := f.block, f.started, f.err
	f.mu.Unlock()
	if started != nil {
		started <- struct{}{}
	}
	if block != nil {
		<-block
	}
	if err != nil {
		return nil, err
	}
	return &aitutor.Response{
		Answer: fmt.Sprintf("respuesta %d sobre %s", len(f.calls), req.NoteTitle), Provider: "mock",
		ContextTruncated: req.ContentTruncated, ContextChars: utf8.RuneCountInString(req.NoteContent),
		ContextTotalChars: req.ContentTotalChars, HistoryTurnsUsed: len(req.History) / 2, Remaining: 19, Limit: 20, QuotaCost: quotaCostFor(req),
	}, nil
}

func quotaCostFor(req aitutor.Request) int {
	if len(req.Attachments) > 0 {
		return 2
	}
	return 1
}

func (f *fakeTutorAI) count() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.calls)
}

func (f *fakeTutorAI) last() aitutor.Request {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.calls[len(f.calls)-1]
}

type tutorEnv struct {
	r       *gin.Engine
	svc     *service.NoteService
	tutor   *service.NoteTutorService
	drive   *drive.MockClient
	notes   *service.MemoryNoteStore
	shared  *service.MemorySharedStore
	social  *service.MemorySocialResolver
	store   *service.MemoryTutorConversationStore
	consent *service.MemoryTutorConsentStore
	ai      *fakeTutorAI
}

type tutorOpts struct {
	limits    *service.NoteTutorLimits
	withoutAI bool
	noHistory bool
	// noConsent: sin almacén de consentimiento (migración 010 ausente).
	noConsent bool
}

func setupTutor(t *testing.T, opts tutorOpts) *tutorEnv {
	t.Helper()
	driveMock := drive.NewMockClient()
	noteStore := service.NewMemoryNoteStore()
	likeStore := service.NewMemoryLikeStore()
	likeStore.SetNoteStore(noteStore)
	sharedStore := service.NewMemorySharedStore()
	social := service.NewMemorySocialResolver()
	svc := service.NewNoteService(noteStore, service.NewMemoryAttachmentStore(), service.NewMemorySavedStore(), likeStore, sharedStore, driveMock, social)
	ai := &fakeTutorAI{}
	var client aitutor.Client
	if !opts.withoutAI {
		client = ai
	}
	limits := service.DefaultNoteTutorLimits()
	if opts.limits != nil {
		limits = *opts.limits
	}
	tutorSvc := service.NewNoteTutorService(svc, client, limits)
	store := service.NewMemoryTutorConversationStore()
	// Reloj creciente: orden por actividad determinista.
	var mu sync.Mutex
	clock := time.Date(2026, 12, 1, 10, 0, 0, 0, time.UTC)
	store.SetClock(func() time.Time {
		mu.Lock()
		defer mu.Unlock()
		clock = clock.Add(time.Second)
		return clock
	})
	if !opts.noHistory {
		tutorSvc.SetConversationStore(store)
	}
	consent := service.NewMemoryTutorConsentStore()
	if !opts.noConsent {
		tutorSvc.SetConsentStore(consent)
	}
	tutor := NewNoteTutorHandler(tutorSvc)
	h := NewNoteHandler(svc)
	authMw := middleware.NewAuthMiddleware(&middleware.SimpleHS256Validator{Secret: []byte(testSecret), Issuer: testIssuer, Audience: testAudience})
	r := gin.New()
	prot := r.Group("")
	prot.Use(authMw.RequireAuth())
	prot.GET("/notes/:id", h.Get)
	prot.DELETE("/notes/:id", h.Delete)
	prot.POST("/notes/:id/ai/ask", tutor.Ask)
	prot.GET("/notes/:id/ai/quota", tutor.Quota)
	prot.POST("/notes/:id/ai/attachments/preview", tutor.PreviewAttachments)
	prot.GET("/notes/:id/ai/attachments/status", tutor.AttachmentStatus)
	prot.GET("/notes/ai/attachment-consent", tutor.GetConsent)
	prot.PUT("/notes/ai/attachment-consent", tutor.GrantConsent)
	prot.DELETE("/notes/ai/attachment-consent", tutor.RevokeConsent)
	prot.GET("/notes/:id/ai/conversations", tutor.ListConversations)
	prot.POST("/notes/:id/ai/conversations", tutor.CreateConversation)
	prot.GET("/notes/:id/ai/conversations/:conversationId", tutor.GetConversation)
	prot.DELETE("/notes/:id/ai/conversations/:conversationId", tutor.DeleteConversation)
	return &tutorEnv{r: r, svc: svc, tutor: tutorSvc, drive: driveMock, notes: noteStore, shared: sharedStore, social: social, store: store, consent: consent, ai: ai}
}

func (e *tutorEnv) note(t *testing.T, owner, visibility, content string) string {
	t.Helper()
	n, err := e.svc.Create(context.Background(), owner, "Integrales definidas", nil, visibility, &content, "")
	if err != nil {
		t.Fatal(err)
	}
	return n.ID
}

func req(e *tutorEnv, method, user, path, body string, headers ...string) *httptest.ResponseRecorder {
	var r *http.Request
	if body == "" {
		r = httptest.NewRequest(method, path, nil)
	} else {
		r = httptest.NewRequest(method, path, strings.NewReader(body))
	}
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set("Authorization", "Bearer "+genToken(user, "student"))
	for i := 0; i+1 < len(headers); i += 2 {
		r.Header.Set(headers[i], headers[i+1])
	}
	w := httptest.NewRecorder()
	e.r.ServeHTTP(w, r)
	return w
}

func ask(e *tutorEnv, user, noteID, question, conversationID string, headers ...string) *httptest.ResponseRecorder {
	body, _ := json.Marshal(map[string]string{"question": question, "conversation_id": conversationID})
	if conversationID == "" {
		body, _ = json.Marshal(map[string]string{"question": question})
	}
	return req(e, http.MethodPost, user, "/notes/"+noteID+"/ai/ask", string(body), headers...)
}

func tutorCode(w *httptest.ResponseRecorder) string {
	var b struct {
		Error struct {
			Code string `json:"code"`
		} `json:"error"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &b)
	return b.Error.Code
}

func decodeAnswer(t *testing.T, w *httptest.ResponseRecorder) service.NoteTutorAnswer {
	t.Helper()
	if w.Code != http.StatusOK {
		t.Fatalf("esperaba 200: %d %s", w.Code, w.Body.String())
	}
	var a service.NoteTutorAnswer
	if err := json.Unmarshal(w.Body.Bytes(), &a); err != nil {
		t.Fatal(err)
	}
	return a
}

type conversationView struct {
	Conversation model.TutorConversation `json:"conversation"`
	Messages     []model.TutorMessage    `json:"messages"`
}

func getConv(t *testing.T, e *tutorEnv, user, noteID, convID string) (conversationView, *httptest.ResponseRecorder) {
	t.Helper()
	w := req(e, http.MethodGet, user, "/notes/"+noteID+"/ai/conversations/"+convID, "")
	var v conversationView
	_ = json.Unmarshal(w.Body.Bytes(), &v)
	return v, w
}

func listConv(t *testing.T, e *tutorEnv, user, noteID string) ([]model.TutorConversation, *httptest.ResponseRecorder) {
	t.Helper()
	w := req(e, http.MethodGet, user, "/notes/"+noteID+"/ai/conversations", "")
	var v struct {
		Conversations []model.TutorConversation `json:"conversations"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &v)
	return v.Conversations, w
}

// --- Primera pregunta, contenido real y conversación nueva ---

func TestTutor_PrimeraPreguntaCreaConversacionYGuardaIntercambio(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "La integral definida calcula el área bajo la curva.")
	tok := genToken(owner, "student")
	r := httptest.NewRequest(http.MethodPost, "/notes/"+id+"/ai/ask", strings.NewReader(`{"question":"  ¿Por qué se usa una integral definida?  "}`))
	r.Header.Set("Authorization", "Bearer "+tok)
	w := httptest.NewRecorder()
	e.r.ServeHTTP(w, r)
	a := decodeAnswer(t, w)

	if a.Conversation == nil || a.Conversation.Title != "¿Por qué se usa una integral definida?" || a.Conversation.MessageCount != 2 {
		t.Fatalf("conversación inesperada: %+v", a.Conversation)
	}
	if a.UserMessage == nil || a.UserMessage.Role != "user" || a.AssistantMessage == nil || a.AssistantMessage.Content != a.Answer || a.Replayed {
		t.Fatalf("intercambio inesperado: %+v / %+v", a.UserMessage, a.AssistantMessage)
	}
	if a.Remaining == nil || *a.Remaining != 19 {
		t.Fatalf("remaining: %v", a.Remaining)
	}
	got := e.ai.last()
	if got.NoteContent != "La integral definida calcula el área bajo la curva." || len(got.History) != 0 {
		t.Fatalf("la IA debe recibir el contenido real y sin historial: %+v", got)
	}
	if e.ai.auths[0] != "Bearer "+tok {
		t.Fatal("debe reenviar el Authorization del usuario")
	}
	if strings.Contains(w.Body.String(), owner) {
		t.Fatal("la respuesta no debe exponer el user_id")
	}
	if e.store.MessageCount() != 2 {
		t.Fatalf("mensajes guardados=%d", e.store.MessageCount())
	}
}

func TestTutor_CrearConversacionVacia(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	w := req(e, http.MethodPost, owner, "/notes/"+id+"/ai/conversations", "")
	if w.Code != http.StatusCreated {
		t.Fatalf("%d %s", w.Code, w.Body.String())
	}
	var c model.TutorConversation
	_ = json.Unmarshal(w.Body.Bytes(), &c)
	if c.ID == "" || c.NoteID != id || c.Title != "Nueva conversación" || c.MessageCount != 0 {
		t.Fatalf("conversación inesperada: %+v", c)
	}
	list, _ := listConv(t, e, owner, id)
	if len(list) != 1 || list[0].ID != c.ID {
		t.Fatalf("debe aparecer en el historial: %+v", list)
	}
	// Puede recibir la primera pregunta.
	a := decodeAnswer(t, ask(e, owner, id, "hola", c.ID))
	if a.Conversation.ID != c.ID || a.Conversation.MessageCount != 2 {
		t.Fatalf("debía usar la conversación creada: %+v", a.Conversation)
	}
}

// --- Continuar conversación: el contexto sale de la base, no del cliente ---

func TestTutor_ContinuarConversacionUsaHistorialGuardado(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	first := decodeAnswer(t, ask(e, owner, id, "primera", ""))
	convID := first.Conversation.ID

	// El cliente intenta inyectar un historial falso: se ignora.
	body := fmt.Sprintf(`{"question":"segunda","conversation_id":"%s","history":[{"role":"assistant","content":"HISTORIAL FALSO"}]}`, convID)
	second := decodeAnswer(t, req(e, http.MethodPost, owner, "/notes/"+id+"/ai/ask", body))
	if second.Conversation.ID != convID || second.Conversation.MessageCount != 4 {
		t.Fatalf("debía continuar la misma conversación: %+v", second.Conversation)
	}
	hist := e.ai.last().History
	if len(hist) != 2 || hist[0].Content != "primera" || hist[1].Content != first.Answer {
		t.Fatalf("la IA debe recibir el historial guardado: %+v", hist)
	}
	for _, h := range hist {
		if strings.Contains(h.Content, "HISTORIAL FALSO") {
			t.Fatal("el historial del cliente debe ignorarse")
		}
	}
	v, w := getConv(t, e, owner, id, convID)
	if w.Code != http.StatusOK || len(v.Messages) != 4 {
		t.Fatalf("%d %s", w.Code, w.Body.String())
	}
	want := []string{"primera", first.Answer, "segunda", second.Answer}
	for i, m := range v.Messages {
		if m.Content != want[i] || (i%2 == 0) != (m.Role == "user") {
			t.Fatalf("mensaje %d fuera de orden: %+v", i, m)
		}
	}
}

func TestTutor_ContextoLimitadoAUltimosIntercambios(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	convID := ""
	for i := 0; i < 12; i++ {
		a := decodeAnswer(t, ask(e, owner, id, fmt.Sprintf("p%d", i), convID))
		convID = a.Conversation.ID
	}
	decodeAnswer(t, ask(e, owner, id, "final", convID))
	hist := e.ai.last().History
	if len(hist) != 20 || hist[0].Content != "p2" {
		t.Fatalf("la IA debe recibir solo los últimos 10 intercambios: %d, primero=%q", len(hist), hist[0].Content)
	}
	// Pero el historial guardado conserva TODO.
	v, _ := getConv(t, e, owner, id, convID)
	if len(v.Messages) != 26 {
		t.Fatalf("se deben conservar todos los mensajes: %d", len(v.Messages))
	}
}

// --- Historial: listado, orden y conversaciones independientes ---

func TestTutor_DosConversacionesIndependientesYOrdenPorActividad(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	a := decodeAnswer(t, ask(e, owner, id, "tema A", ""))
	b := decodeAnswer(t, ask(e, owner, id, "tema B", ""))
	if a.Conversation.ID == b.Conversation.ID {
		t.Fatal("deben ser conversaciones distintas")
	}
	list, w := listConv(t, e, owner, id)
	if w.Code != http.StatusOK || len(list) != 2 || list[0].ID != b.Conversation.ID {
		t.Fatalf("orden por actividad (más reciente primero): %+v", list)
	}
	// Continuar A la sube al primer lugar; B no recibe sus mensajes.
	decodeAnswer(t, ask(e, owner, id, "seguimos con A", a.Conversation.ID))
	if hist := e.ai.last().History; len(hist) != 2 || hist[0].Content != "tema A" {
		t.Fatalf("el contexto de A no debe mezclarse con B: %+v", hist)
	}
	list, _ = listConv(t, e, owner, id)
	if list[0].ID != a.Conversation.ID || list[0].MessageCount != 4 || list[1].MessageCount != 2 {
		t.Fatalf("A debe ser la más reciente: %+v", list)
	}
	vb, _ := getConv(t, e, owner, id, b.Conversation.ID)
	if len(vb.Messages) != 2 || vb.Messages[0].Content != "tema B" {
		t.Fatalf("B intacta: %+v", vb.Messages)
	}
}

func TestTutor_HistorialVacio(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	list, w := listConv(t, e, owner, id)
	if w.Code != http.StatusOK || list == nil || len(list) != 0 || !strings.Contains(w.Body.String(), `"conversations":[]`) {
		t.Fatalf("historial vacío: %d %s", w.Code, w.Body.String())
	}
}

func TestTutor_TituloBreveDesdeLaPrimeraPregunta(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	long := "Explícame con detalle por qué la integral definida de una función continua representa el área bajo la curva y cómo se calcula"
	a := decodeAnswer(t, ask(e, owner, id, long, ""))
	title := a.Conversation.Title
	if utf8.RuneCountInString(title) > 61 || !strings.HasSuffix(title, "…") || !strings.HasPrefix(title, "Explícame con detalle") {
		t.Fatalf("título inesperado: %q", title)
	}
	if a.UserMessage.Content != long {
		t.Fatal("el mensaje debe conservar la pregunta completa")
	}
}

// --- Aislamiento entre usuarios y entre apuntes ---

func TestTutor_AislamientoEntreUsuarios(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner, other := uuid.NewString(), uuid.NewString()
	id := e.note(t, owner, "public", "apunte público")
	mine := decodeAnswer(t, ask(e, owner, id, "pregunta del autor", ""))
	theirs := decodeAnswer(t, ask(e, other, id, "pregunta de otro", ""))

	list, _ := listConv(t, e, other, id)
	if len(list) != 1 || list[0].ID != theirs.Conversation.ID {
		t.Fatalf("cada usuario ve solo sus conversaciones: %+v", list)
	}
	calls := e.ai.count()
	for name, w := range map[string]*httptest.ResponseRecorder{
		"leer ajena":      req(e, http.MethodGet, other, "/notes/"+id+"/ai/conversations/"+mine.Conversation.ID, ""),
		"continuar ajena": ask(e, other, id, "intrusión", mine.Conversation.ID),
		"borrar ajena":    req(e, http.MethodDelete, other, "/notes/"+id+"/ai/conversations/"+mine.Conversation.ID, ""),
	} {
		if w.Code != http.StatusNotFound || tutorCode(w) != "conversation_not_found" {
			t.Errorf("%s: %d %s", name, w.Code, w.Body.String())
		}
	}
	if e.ai.count() != calls {
		t.Fatal("una conversación ajena no debe llegar a la IA")
	}
	v, _ := getConv(t, e, owner, id, mine.Conversation.ID)
	if len(v.Messages) != 2 {
		t.Fatal("la conversación del autor debe quedar intacta")
	}
}

func TestTutor_AislamientoEntreApuntes(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	n1 := e.note(t, owner, "private", "apunte uno")
	n2 := e.note(t, owner, "private", "apunte dos")
	c1 := decodeAnswer(t, ask(e, owner, n1, "sobre el uno", ""))
	calls := e.ai.count()
	for name, w := range map[string]*httptest.ResponseRecorder{
		"leer con otro apunte":      req(e, http.MethodGet, owner, "/notes/"+n2+"/ai/conversations/"+c1.Conversation.ID, ""),
		"continuar con otro apunte": ask(e, owner, n2, "mezcla", c1.Conversation.ID),
		"borrar con otro apunte":    req(e, http.MethodDelete, owner, "/notes/"+n2+"/ai/conversations/"+c1.Conversation.ID, ""),
	} {
		if w.Code != http.StatusNotFound || tutorCode(w) != "conversation_not_found" {
			t.Errorf("%s: %d %s", name, w.Code, w.Body.String())
		}
	}
	if e.ai.count() != calls {
		t.Fatal("no debe llamarse a la IA con una conversación de otro apunte")
	}
	if list, _ := listConv(t, e, owner, n2); len(list) != 0 {
		t.Fatalf("el historial de n2 debe estar vacío: %+v", list)
	}
}

// --- Permisos sobre el apunte ---

func TestTutor_SinAccesoAlApunte(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner, stranger := uuid.NewString(), uuid.NewString()
	id := e.note(t, owner, "private", "secreto")
	missing := uuid.NewString()
	ref := req(e, http.MethodGet, stranger, "/notes/"+missing, "")
	for name, w := range map[string]*httptest.ResponseRecorder{
		"preguntar":    ask(e, stranger, id, "¿qué dice?", ""),
		"listar":       req(e, http.MethodGet, stranger, "/notes/"+id+"/ai/conversations", ""),
		"crear":        req(e, http.MethodPost, stranger, "/notes/"+id+"/ai/conversations", ""),
		"get inexist.": req(e, http.MethodGet, stranger, "/notes/"+missing+"/ai/conversations", ""),
	} {
		if w.Code != http.StatusNotFound || w.Body.String() != ref.Body.String() {
			t.Errorf("%s: debe ser el mismo 404 que un apunte inexistente: %d %s (ref %s)", name, w.Code, w.Body.String(), ref.Body.String())
		}
	}
	if e.ai.count() != 0 || e.store.MessageCount() != 0 {
		t.Fatal("sin acceso no se llama a la IA ni se guarda nada")
	}
}

func TestTutor_RevocacionDePermisosBloqueaElHistorial(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	ctx := context.Background()
	owner, member, group := uuid.NewString(), uuid.NewString(), uuid.NewString()
	id := e.note(t, owner, "private", "apunte de grupo")
	share, err := e.shared.Create(ctx, id, group, false, "restricted", 0)
	if err != nil {
		t.Fatal(err)
	}
	e.social.AddMember(member, group)
	c := decodeAnswer(t, ask(e, member, id, "pregunta del miembro", ""))

	// Se revoca el acceso: el autor retira el apunte del grupo.
	if err := e.shared.Delete(ctx, share.ID); err != nil {
		t.Fatal(err)
	}
	calls := e.ai.count()
	for name, w := range map[string]*httptest.ResponseRecorder{
		"listar":    req(e, http.MethodGet, member, "/notes/"+id+"/ai/conversations", ""),
		"recuperar": req(e, http.MethodGet, member, "/notes/"+id+"/ai/conversations/"+c.Conversation.ID, ""),
		"continuar": ask(e, member, id, "¿sigo viendo el apunte?", c.Conversation.ID),
	} {
		if w.Code != http.StatusNotFound || tutorCode(w) != "not_found" {
			t.Errorf("%s tras revocar: %d %s", name, w.Code, w.Body.String())
		}
	}
	if e.ai.count() != calls {
		t.Fatal("una conversación guardada no debe dar acceso a un apunte revocado")
	}
	// Puede borrar lo suyo aunque ya no lea el apunte.
	if w := req(e, http.MethodDelete, member, "/notes/"+id+"/ai/conversations/"+c.Conversation.ID, ""); w.Code != http.StatusNoContent {
		t.Fatalf("borrar propia tras revocar: %d %s", w.Code, w.Body.String())
	}
}

// --- Eliminación ---

func TestTutor_EliminarConversacionYSusMensajes(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	keep := decodeAnswer(t, ask(e, owner, id, "conservar", ""))
	gone := decodeAnswer(t, ask(e, owner, id, "borrar", ""))
	decodeAnswer(t, ask(e, owner, id, "borrar 2", gone.Conversation.ID))
	if e.store.MessageCount() != 6 {
		t.Fatalf("mensajes=%d", e.store.MessageCount())
	}
	if w := req(e, http.MethodDelete, owner, "/notes/"+id+"/ai/conversations/"+gone.Conversation.ID, ""); w.Code != http.StatusNoContent {
		t.Fatalf("%d %s", w.Code, w.Body.String())
	}
	if e.store.MessageCount() != 2 {
		t.Fatalf("deben borrarse sus 4 mensajes: quedan %d", e.store.MessageCount())
	}
	if _, w := getConv(t, e, owner, id, gone.Conversation.ID); w.Code != http.StatusNotFound {
		t.Fatalf("la conversación borrada no debe existir: %d", w.Code)
	}
	list, _ := listConv(t, e, owner, id)
	if len(list) != 1 || list[0].ID != keep.Conversation.ID {
		t.Fatalf("la otra conversación debe quedar intacta: %+v", list)
	}
	// Borrar de nuevo / inexistente.
	if w := req(e, http.MethodDelete, owner, "/notes/"+id+"/ai/conversations/"+gone.Conversation.ID, ""); w.Code != http.StatusNotFound {
		t.Fatalf("segundo borrado: %d", w.Code)
	}
	// El apunte sigue existiendo.
	if w := req(e, http.MethodGet, owner, "/notes/"+id, ""); w.Code != http.StatusOK {
		t.Fatalf("eliminar una conversación no debe tocar el apunte: %d", w.Code)
	}
}

func TestTutor_ConversacionInexistenteOMalFormada(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	for _, cid := range []string{uuid.NewString(), "no-es-uuid"} {
		if _, w := getConv(t, e, owner, id, cid); w.Code != http.StatusNotFound || tutorCode(w) != "conversation_not_found" {
			t.Errorf("get %s: %d %s", cid, w.Code, w.Body.String())
		}
		if w := ask(e, owner, id, "hola", cid); w.Code != http.StatusNotFound || tutorCode(w) != "conversation_not_found" {
			t.Errorf("ask %s: %d %s", cid, w.Code, w.Body.String())
		}
	}
	if e.ai.count() != 0 {
		t.Fatal("una conversación inexistente no llega a la IA")
	}
}

// --- Fallos de la IA: nada se guarda ---

func TestTutor_ErroresDeIANoGuardanNada(t *testing.T) {
	cases := []struct {
		name   string
		err    error
		status int
		code   string
	}{
		{"timeout", &aitutor.Error{Kind: aitutor.KindTimeout}, 504, "ai_timeout"},
		{"503 alta demanda", &aitutor.Error{Kind: aitutor.KindUnavailable, Status: 503, Code: "ai_overloaded"}, 503, "ai_overloaded"},
		{"sin conexión con AI", &aitutor.Error{Kind: aitutor.KindUnavailable, Code: "network"}, 503, "ai_unavailable"},
		{"cuota", &aitutor.Error{Kind: aitutor.KindRateLimited, RetryAfterSeconds: 120}, 429, "rate_limited"},
		{"proveedor", &aitutor.Error{Kind: aitutor.KindProvider}, 502, "ai_provider_error"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			e := setupTutor(t, tutorOpts{})
			owner := uuid.NewString()
			id := e.note(t, owner, "private", "contenido")
			ok := decodeAnswer(t, ask(e, owner, id, "previa", ""))
			e.ai.err = tc.err
			w := ask(e, owner, id, "falla", ok.Conversation.ID)
			if w.Code != tc.status || tutorCode(w) != tc.code {
				t.Fatalf("%d %s", w.Code, w.Body.String())
			}
			if tc.status == 429 && w.Header().Get("Retry-After") != "120" {
				t.Fatal("429 debe indicar Retry-After")
			}
			v, _ := getConv(t, e, owner, id, ok.Conversation.ID)
			if len(v.Messages) != 2 || e.store.MessageCount() != 2 {
				t.Fatalf("no debe guardarse la pregunta fallida: %+v", v.Messages)
			}
			// Primera pregunta fallida: tampoco se crea conversación.
			w = ask(e, owner, id, "nueva que falla", "")
			if list, _ := listConv(t, e, owner, id); len(list) != 1 {
				t.Fatalf("no debe crearse una conversación vacía tras un fallo: %+v", list)
			}
			_ = w
		})
	}
}

func TestTutor_ErrorAlGuardarNoDejaMensajesAMedias(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	e.store.FailSave = fmt.Errorf("base caída")
	w := ask(e, owner, id, "hola", "")
	if w.Code != http.StatusInternalServerError || tutorCode(w) != "ai_history_save_failed" {
		t.Fatalf("%d %s", w.Code, w.Body.String())
	}
	if e.store.MessageCount() != 0 {
		t.Fatal("nada debe quedar guardado")
	}
}

// --- Idempotencia, duplicados y concurrencia ---

func TestTutor_ReintentoIdempotenteNoDuplica(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	key := uuid.NewString()
	first := decodeAnswer(t, ask(e, owner, id, "¿qué es?", "", "X-Idempotency-Key", key))
	// Reintento (p. ej. se perdió la respuesta): sin conversation_id aún.
	again := decodeAnswer(t, ask(e, owner, id, "¿qué es?", "", "X-Idempotency-Key", key))
	if !again.Replayed || again.Answer != first.Answer || again.Conversation.ID != first.Conversation.ID || again.Remaining != nil {
		t.Fatalf("debía repetir el intercambio guardado: %+v", again)
	}
	// Reintento ya con la conversación.
	again2 := decodeAnswer(t, ask(e, owner, id, "¿qué es?", first.Conversation.ID, "X-Idempotency-Key", key))
	if !again2.Replayed || again2.AssistantMessage.ID != first.AssistantMessage.ID {
		t.Fatalf("debía repetir: %+v", again2)
	}
	if e.ai.count() != 1 || e.store.MessageCount() != 2 {
		t.Fatalf("sin duplicados: llamadas IA=%d mensajes=%d", e.ai.count(), e.store.MessageCount())
	}
	if list, _ := listConv(t, e, owner, id); len(list) != 1 {
		t.Fatalf("una sola conversación: %+v", list)
	}
	// Misma clave con otra pregunta: conflicto.
	if w := ask(e, owner, id, "otra pregunta", first.Conversation.ID, "X-Idempotency-Key", key); w.Code != http.StatusConflict {
		t.Fatalf("misma clave, otra pregunta: %d %s", w.Code, w.Body.String())
	}
	// Clave inválida.
	if w := ask(e, owner, id, "x", "", "X-Idempotency-Key", "con espacios"); w.Code != http.StatusBadRequest || tutorCode(w) != "invalid_request_id" {
		t.Fatalf("clave inválida: %d %s", w.Code, w.Body.String())
	}
	// Otro usuario con la misma clave no ve el intercambio ajeno.
	other := uuid.NewString()
	e2 := e.note(t, other, "private", "otro")
	if a := decodeAnswer(t, ask(e, other, e2, "¿qué es?", "", "X-Idempotency-Key", key)); a.Replayed {
		t.Fatal("la idempotencia es por usuario y apunte")
	}
}

func TestTutor_PreguntaEnCursoDevuelve409(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	conv := decodeAnswer(t, ask(e, owner, id, "inicio", ""))
	e.ai.block = make(chan struct{})
	e.ai.started = make(chan struct{}, 1)
	done := make(chan *httptest.ResponseRecorder, 1)
	go func() { done <- ask(e, owner, id, "lenta", conv.Conversation.ID) }()
	<-e.ai.started
	w := ask(e, owner, id, "simultánea", conv.Conversation.ID)
	if w.Code != http.StatusConflict || tutorCode(w) != "conversation_busy" {
		t.Fatalf("la segunda pregunta simultánea debe dar 409: %d %s", w.Code, w.Body.String())
	}
	close(e.ai.block)
	if first := <-done; first.Code != http.StatusOK {
		t.Fatalf("la primera debe completarse: %d", first.Code)
	}
	v, _ := getConv(t, e, owner, id, conv.Conversation.ID)
	if len(v.Messages) != 4 {
		t.Fatalf("solo la primera se guarda: %d mensajes", len(v.Messages))
	}
}

// Si el cliente se desconecta (cierra la app) mientras la IA responde, la
// respuesta se guarda igualmente.
func TestTutor_ClienteDesconectadoGuardaLaRespuesta(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	e.ai.block = make(chan struct{})
	e.ai.started = make(chan struct{}, 1)
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		_, err := e.tutor.Ask(ctx, owner, "Bearer x", id, "pregunta", "", "clave-1")
		done <- err
	}()
	<-e.ai.started
	cancel() // la app se cerró
	if e.ai.ctxs[0].Err() != nil {
		t.Fatal("la llamada a la IA no debe cancelarse con el cliente")
	}
	close(e.ai.block)
	if err := <-done; err != nil {
		t.Fatalf("el intercambio debe completarse: %v", err)
	}
	list, _ := listConv(t, e, owner, id)
	if len(list) != 1 || list[0].MessageCount != 2 {
		t.Fatalf("la respuesta debe quedar en el historial: %+v", list)
	}
}

// --- Validaciones y disponibilidad ---

func TestTutor_ValidacionesSinLlamarALaIA(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	cases := []struct {
		name, body, code string
		status           int
	}{
		{"contenido enviado por el cliente", `{"question":"hola","content":"otro texto"}`, "bad_request", 400},
		{"user_id enviado por el cliente", `{"question":"hola","user_id":"otro"}`, "bad_request", 400},
		{"json inválido", `{"question":`, "bad_request", 400},
		{"pregunta vacía", `{"question":"   "}`, "question_required", 400},
		{"pregunta larga", fmt.Sprintf(`{"question":"%s"}`, strings.Repeat("á", 2001)), "question_too_long", 400},
	}
	for _, tc := range cases {
		w := req(e, http.MethodPost, owner, "/notes/"+id+"/ai/ask", tc.body)
		if w.Code != tc.status || tutorCode(w) != tc.code {
			t.Errorf("%s: %d %s", tc.name, w.Code, w.Body.String())
		}
	}
	if e.ai.count() != 0 || e.store.MessageCount() != 0 {
		t.Fatal("las peticiones inválidas no llegan a la IA ni se guardan")
	}
}

func TestTutor_SinServicioDeIAOSinHistorial(t *testing.T) {
	e := setupTutor(t, tutorOpts{withoutAI: true})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	if w := ask(e, owner, id, "hola", ""); w.Code != http.StatusServiceUnavailable || tutorCode(w) != "ai_unavailable" {
		t.Fatalf("sin IA: %d %s", w.Code, w.Body.String())
	}
	e2 := setupTutor(t, tutorOpts{noHistory: true})
	id2 := e2.note(t, owner, "private", "contenido")
	for name, w := range map[string]*httptest.ResponseRecorder{
		"ask":    ask(e2, owner, id2, "hola", ""),
		"listar": req(e2, http.MethodGet, owner, "/notes/"+id2+"/ai/conversations", ""),
	} {
		if w.Code != http.StatusServiceUnavailable || tutorCode(w) != "ai_history_unavailable" {
			t.Errorf("sin migración 008 (%s): %d %s", name, w.Code, w.Body.String())
		}
	}
	if e2.ai.count() != 0 {
		t.Fatal("sin historial no se llama a la IA")
	}
}

func TestTutor_RecorteDeContexto(t *testing.T) {
	limits := service.DefaultNoteTutorLimits()
	limits.MaxContextChars = 100
	e := setupTutor(t, tutorOpts{limits: &limits})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", strings.Repeat("línea del apunte\n", 50))
	a := decodeAnswer(t, ask(e, owner, id, "resume", ""))
	got := e.ai.last()
	if !got.ContentTruncated || utf8.RuneCountInString(got.NoteContent) > 100 || got.ContentTotalChars != 850 {
		t.Fatalf("recorte: %+v", got)
	}
	if !a.ContextTruncated || a.ContextTotalChars != 850 {
		t.Fatalf("el cliente debe saber que el contexto es parcial: %+v", a)
	}
}

func TestTutor_DriveNoDisponibleNoLlamaALaIA(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	n, err := e.svc.Create(context.Background(), owner, "t", nil, "private", ptr("contenido"), "")
	if err != nil {
		t.Fatal(err)
	}
	e.drive.InjectGetError(*n.ExternalFileID, &drive.DriveError{Code: 404, Message: "no existe"})
	w := ask(e, owner, n.ID, "hola", "")
	if w.Code != http.StatusNotFound || tutorCode(w) != "note_unavailable" {
		t.Fatalf("%d %s", w.Code, w.Body.String())
	}
	if e.ai.count() != 0 || e.store.MessageCount() != 0 {
		t.Fatal("sin contenido de Drive no se llama a la IA ni se guarda nada")
	}
}

// Al eliminar el apunte, su historial deja de ser accesible (en PostgreSQL
// se borra por ON DELETE CASCADE; aquí se simula).
func TestTutor_ApunteEliminadoNoExponeHistorial(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	c := decodeAnswer(t, ask(e, owner, id, "hola", ""))
	if w := req(e, http.MethodDelete, owner, "/notes/"+id, ""); w.Code != http.StatusNoContent && w.Code != http.StatusOK {
		t.Fatalf("borrar apunte: %d %s", w.Code, w.Body.String())
	}
	e.store.DeleteByNote(id)
	for name, w := range map[string]*httptest.ResponseRecorder{
		"listar":    req(e, http.MethodGet, owner, "/notes/"+id+"/ai/conversations", ""),
		"recuperar": req(e, http.MethodGet, owner, "/notes/"+id+"/ai/conversations/"+c.Conversation.ID, ""),
	} {
		if w.Code != http.StatusNotFound && w.Code != http.StatusGone {
			t.Errorf("%s tras borrar el apunte: %d %s", name, w.Code, w.Body.String())
		}
	}
}

func ptr(s string) *string { return &s }

// --- Concurrencia entre réplicas (turno en la base, no solo mutex local) ---

// replica crea otra "réplica" de Notes: otro NoteTutorService (con su propio
// bloqueo en proceso) sobre el MISMO almacén de historial (la misma base).
func (e *tutorEnv) replica() *gin.Engine {
	tutorSvc := service.NewNoteTutorService(e.svc, e.ai, service.DefaultNoteTutorLimits())
	tutorSvc.SetConversationStore(e.store)
	h := NewNoteTutorHandler(tutorSvc)
	authMw := middleware.NewAuthMiddleware(&middleware.SimpleHS256Validator{Secret: []byte(testSecret), Issuer: testIssuer, Audience: testAudience})
	r := gin.New()
	prot := r.Group("")
	prot.Use(authMw.RequireAuth())
	prot.POST("/notes/:id/ai/ask", h.Ask)
	return r
}

func askOn(r *gin.Engine, user, noteID, question, conversationID string, headers ...string) *httptest.ResponseRecorder {
	body, _ := json.Marshal(map[string]string{"question": question, "conversation_id": conversationID})
	if conversationID == "" {
		body, _ = json.Marshal(map[string]string{"question": question})
	}
	req := httptest.NewRequest(http.MethodPost, "/notes/"+noteID+"/ai/ask", strings.NewReader(string(body)))
	req.Header.Set("Authorization", "Bearer "+genToken(user, "student"))
	for i := 0; i+1 < len(headers); i += 2 {
		req.Header.Set(headers[i], headers[i+1])
	}
	w := httptest.NewRecorder()
	r.ServeHTTP(w, req)
	return w
}

func TestTutor_ConcurrenciaEntreReplicasMismaConversacion(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	other := e.replica()
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	conv := decodeAnswer(t, ask(e, owner, id, "inicio", ""))

	e.ai.block = make(chan struct{})
	e.ai.started = make(chan struct{}, 4)
	done := make(chan *httptest.ResponseRecorder, 1)
	go func() { done <- ask(e, owner, id, "réplica A", conv.Conversation.ID) }()
	<-e.ai.started
	// Otra réplica (otro proceso, sin compartir mutex) intenta la misma
	// conversación: el turno en la base la rechaza.
	w := askOn(other, owner, id, "réplica B", conv.Conversation.ID)
	if w.Code != http.StatusConflict || tutorCode(w) != "conversation_busy" {
		t.Fatalf("la otra réplica debe recibir 409: %d %s", w.Code, w.Body.String())
	}
	close(e.ai.block)
	if first := <-done; first.Code != http.StatusOK {
		t.Fatalf("la primera debe completarse: %d %s", first.Code, first.Body.String())
	}
	v, _ := getConv(t, e, owner, id, conv.Conversation.ID)
	want := []string{"inicio", "", "réplica A", ""}
	if len(v.Messages) != 4 || v.Messages[2].Content != want[2] {
		t.Fatalf("orden consistente y sin la pregunta rechazada: %+v", v.Messages)
	}
	// Liberado el turno, la otra réplica puede continuar.
	e.ai.block, e.ai.started = nil, nil
	if w := askOn(other, owner, id, "réplica B otra vez", conv.Conversation.ID); w.Code != http.StatusOK {
		t.Fatalf("tras liberar el turno: %d %s", w.Code, w.Body.String())
	}
}

func TestTutor_ConcurrenciaConversacionesDistintasNoSeBloquean(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	other := e.replica()
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	a := decodeAnswer(t, ask(e, owner, id, "A", ""))
	b := decodeAnswer(t, ask(e, owner, id, "B", ""))

	e.ai.block = make(chan struct{})
	e.ai.started = make(chan struct{}, 4)
	results := make(chan *httptest.ResponseRecorder, 2)
	go func() { results <- ask(e, owner, id, "sigue A", a.Conversation.ID) }()
	go func() { results <- askOn(other, owner, id, "sigue B", b.Conversation.ID) }()
	<-e.ai.started
	<-e.ai.started // ambas llegaron a la IA a la vez: no se bloquean entre sí
	close(e.ai.block)
	for i := 0; i < 2; i++ {
		if w := <-results; w.Code != http.StatusOK {
			t.Fatalf("conversaciones distintas no deben bloquearse: %d %s", w.Code, w.Body.String())
		}
	}
}

// Reintentos concurrentes de la MISMA primera pregunta desde dos réplicas:
// una sola conversación y un solo intercambio guardados.
func TestTutor_ReintentoConcurrenteEntreReplicasNoDuplica(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	other := e.replica()
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	key := uuid.NewString()
	e.ai.block = make(chan struct{})
	e.ai.started = make(chan struct{}, 4)
	results := make(chan *httptest.ResponseRecorder, 2)
	go func() { results <- ask(e, owner, id, "primera", "", "X-Idempotency-Key", key) }()
	go func() { results <- askOn(other, owner, id, "primera", "", "X-Idempotency-Key", key) }()
	<-e.ai.started
	<-e.ai.started
	close(e.ai.block)
	var convIDs []string
	for i := 0; i < 2; i++ {
		a := decodeAnswer(t, <-results)
		convIDs = append(convIDs, a.Conversation.ID)
	}
	if convIDs[0] != convIDs[1] {
		t.Fatalf("ambas respuestas deben apuntar a la misma conversación: %v", convIDs)
	}
	if e.store.ConversationCount() != 1 || e.store.MessageCount() != 2 {
		t.Fatalf("sin duplicados: convs=%d msgs=%d", e.store.ConversationCount(), e.store.MessageCount())
	}
}

// Un fallo de la IA libera el turno: la siguiente pregunta no queda en 409.
func TestTutor_FalloLiberaElTurno(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	conv := decodeAnswer(t, ask(e, owner, id, "inicio", ""))
	e.ai.err = &aitutor.Error{Kind: aitutor.KindTimeout}
	if w := ask(e, owner, id, "falla", conv.Conversation.ID); w.Code != http.StatusGatewayTimeout {
		t.Fatalf("%d", w.Code)
	}
	e.ai.err = nil
	if w := ask(e, owner, id, "de nuevo", conv.Conversation.ID); w.Code != http.StatusOK {
		t.Fatalf("el turno debe liberarse tras el fallo: %d %s", w.Code, w.Body.String())
	}
}

// --- Paginación ---

type pageView struct {
	Conversations []model.TutorConversation `json:"conversations"`
	NextCursor    string                    `json:"next_cursor"`
}

func TestTutor_PaginacionDeConversaciones(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	for i := 0; i < 25; i++ {
		if _, err := e.store.Create(context.Background(), owner, id, fmt.Sprintf("c%02d", i)); err != nil {
			t.Fatal(err)
		}
	}
	seen := map[string]bool{}
	var titles []string
	cursor := ""
	pages := 0
	for {
		path := "/notes/" + id + "/ai/conversations?limit=10"
		if cursor != "" {
			path += "&cursor=" + cursor
		}
		w := req(e, http.MethodGet, owner, path, "")
		if w.Code != http.StatusOK {
			t.Fatalf("%d %s", w.Code, w.Body.String())
		}
		var p pageView
		_ = json.Unmarshal(w.Body.Bytes(), &p)
		pages++
		for _, c := range p.Conversations {
			if seen[c.ID] {
				t.Fatalf("conversación repetida entre páginas: %s", c.ID)
			}
			seen[c.ID] = true
			titles = append(titles, c.Title)
		}
		if p.NextCursor == "" {
			break
		}
		cursor = p.NextCursor
	}
	if pages != 3 || len(seen) != 25 || titles[0] != "c24" || titles[24] != "c00" {
		t.Fatalf("paginación: páginas=%d total=%d primero=%s último=%s", pages, len(seen), titles[0], titles[len(titles)-1])
	}
	// Por defecto, 20 por página.
	w := req(e, http.MethodGet, owner, "/notes/"+id+"/ai/conversations", "")
	var p pageView
	_ = json.Unmarshal(w.Body.Bytes(), &p)
	if len(p.Conversations) != 20 || p.NextCursor == "" {
		t.Fatalf("página por defecto: %d cursor=%q", len(p.Conversations), p.NextCursor)
	}
	for _, bad := range []string{"cursor=no-base64!", "cursor=Zm9v", "limit=0", "limit=abc"} {
		if w := req(e, http.MethodGet, owner, "/notes/"+id+"/ai/conversations?"+bad, ""); w.Code != http.StatusBadRequest {
			t.Errorf("%s: %d %s", bad, w.Code, w.Body.String())
		}
	}
}

type messagePageView struct {
	Messages      []model.TutorMessage `json:"messages"`
	HasMoreBefore bool                 `json:"has_more_before"`
	BeforeCursor  string               `json:"before_cursor"`
}

func TestTutor_PaginacionDeMensajesSinOcultarNada(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	convID := ""
	for i := 0; i < 60; i++ { // 120 mensajes
		a := decodeAnswer(t, ask(e, owner, id, fmt.Sprintf("p%02d", i), convID))
		convID = a.Conversation.ID
	}
	base := "/notes/" + id + "/ai/conversations/" + convID
	w := req(e, http.MethodGet, owner, base, "")
	var first messagePageView
	_ = json.Unmarshal(w.Body.Bytes(), &first)
	if len(first.Messages) != 100 || !first.HasMoreBefore || first.BeforeCursor == "" {
		t.Fatalf("primera página: %d has_more=%v", len(first.Messages), first.HasMoreBefore)
	}
	if first.Messages[99].Content == "" || first.Messages[98].Content != "p59" {
		t.Fatalf("la primera página son los más recientes: %+v", first.Messages[98])
	}
	w = req(e, http.MethodGet, owner, base+"?before="+first.BeforeCursor, "")
	var older messagePageView
	_ = json.Unmarshal(w.Body.Bytes(), &older)
	if len(older.Messages) != 20 || older.HasMoreBefore || older.BeforeCursor != "" {
		t.Fatalf("segunda página: %d has_more=%v", len(older.Messages), older.HasMoreBefore)
	}
	all := append(older.Messages, first.Messages...)
	for i, m := range all {
		wantRole := "user"
		if i%2 == 1 {
			wantRole = "assistant"
		}
		if m.Role != wantRole || (i%2 == 0 && m.Content != fmt.Sprintf("p%02d", i/2)) {
			t.Fatalf("historial completo y ordenado: mensaje %d = %+v", i, m)
		}
	}
	if w := req(e, http.MethodGet, owner, base+"?before=xxx", ""); w.Code != http.StatusBadRequest {
		t.Fatalf("cursor inválido: %d", w.Code)
	}
}

// --- Cuota del tutor (GET /notes/:id/ai/quota) ---

func TestTutor_CuotaSinConsumirYAislada(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	e.ai.quota = &aitutor.Quota{Limit: 20, Remaining: 7, NextSlotSeconds: 120, WindowSeconds: 3600}

	w := req(e, http.MethodGet, owner, "/notes/"+id+"/ai/quota", "")
	if w.Code != http.StatusOK {
		t.Fatalf("%d %s", w.Code, w.Body.String())
	}
	var q aitutor.Quota
	_ = json.Unmarshal(w.Body.Bytes(), &q)
	if q.Limit != 20 || q.Remaining != 7 || q.NextSlotSeconds != 120 {
		t.Fatalf("cuota: %+v", q)
	}
	if w.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("la cuota no debe cachearse")
	}
	if e.ai.count() != 0 {
		t.Fatal("consultar la cuota no debe preguntar a la IA")
	}
	// Se consulta con el JWT del propio usuario (la IA identifica por él).
	if len(e.ai.quotaAuths) != 1 || !strings.HasPrefix(e.ai.quotaAuths[0], "Bearer ") {
		t.Fatalf("debe reenviar el JWT del usuario: %v", e.ai.quotaAuths)
	}
	// Otro usuario sin acceso al apunte: mismo 404 y sin consultar a la IA.
	if w := req(e, http.MethodGet, uuid.NewString(), "/notes/"+id+"/ai/quota", ""); w.Code != http.StatusNotFound {
		t.Fatalf("sin acceso: %d", w.Code)
	}
	if len(e.ai.quotaAuths) != 1 {
		t.Fatal("sin acceso no debe consultarse la cuota")
	}
	// IA caída: 503 explícito, nunca un valor inventado.
	e.ai.quotaErr = &aitutor.Error{Kind: aitutor.KindUnavailable}
	w = req(e, http.MethodGet, owner, "/notes/"+id+"/ai/quota", "")
	if w.Code != http.StatusServiceUnavailable || tutorCode(w) != "ai_unavailable" || strings.Contains(w.Body.String(), "remaining") {
		t.Fatalf("IA caída: %d %s", w.Code, w.Body.String())
	}
}

func TestTutor_RespuestaIncluyeLimite(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "contenido")
	w := ask(e, owner, id, "hola", "")
	var raw map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &raw)
	if raw["remaining"] != float64(19) || raw["limit"] != float64(20) {
		t.Fatalf("remaining/limit: %v %v", raw["remaining"], raw["limit"])
	}
}
