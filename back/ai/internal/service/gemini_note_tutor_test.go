package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/config"
	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/model"
)

// Todas las pruebas usan un servidor HTTP falso: ninguna llama a Gemini.
// Los tiempos se acortan por configuración (milisegundos) en vez de dormir.

const (
	fakeKey          = "clave-de-prueba-no-real"
	secretNote       = "CONTENIDO-PRIVADO-DEL-APUNTE"
	secretQuestion   = "PREGUNTA-PRIVADA-DEL-ESTUDIANTE"
	secretAnswerText = "RESPUESTA-PRIVADA-DE-GEMINI"
)

// captureLogs redirige tutorLogf durante la prueba y devuelve lo registrado.
func captureLogs(t *testing.T) func() string {
	t.Helper()
	var mu sync.Mutex
	var b strings.Builder
	prev := tutorLogf
	tutorLogf = func(format string, args ...any) {
		mu.Lock()
		defer mu.Unlock()
		fmt.Fprintf(&b, format+"\n", args...)
	}
	t.Cleanup(func() { tutorLogf = prev })
	return func() string {
		mu.Lock()
		defer mu.Unlock()
		return b.String()
	}
}

// fakeCfg: tiempos cortos para pruebas.
func fakeCfg() *config.Config {
	return &config.Config{
		GeminiAPIKey:             fakeKey,
		GeminiModel:              "modelo-test",
		GeminiRateLimit:          5,
		NoteTutorMaxOutputTokens: 1536,
		NoteTutorTimeout:         300 * time.Millisecond,
		NoteTutorTotalTimeout:    700 * time.Millisecond,
		NoteTutorThinkingLevel:   "low",
	}
}

func newFakeGemini(t *testing.T, handler func(w http.ResponseWriter, r *http.Request, body []byte)) (*GeminiAIService, *int32) {
	t.Helper()
	var calls int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&calls, 1)
		body, _ := io.ReadAll(r.Body)
		handler(w, r, body)
	}))
	t.Cleanup(srv.Close)
	s := NewGeminiAIService(fakeCfg())
	s.baseURL = srv.URL
	// Cliente propio del servidor de prueba: evita compartir el pool de
	// http.DefaultTransport entre pruebas (puertos reutilizados por el SO y
	// conexiones obsoletas). Los timeouts los siguen imponiendo los contextos.
	s.httpClient = srv.Client()
	s.retryBackoff = 10 * time.Millisecond
	s.minRetryWindow = 50 * time.Millisecond
	return s, &calls
}

// blockUntilCanceled bloquea el handler hasta que el cliente abandona la
// petición y lo notifica por done (sincronización en vez de esperas fijas).
func blockUntilCanceled(r *http.Request, received chan<- struct{}, done chan<- struct{}) {
	if received != nil {
		received <- struct{}{}
	}
	select {
	case <-r.Context().Done():
	case <-time.After(30 * time.Second): // salvaguarda: nunca debería ocurrir
	}
	if done != nil {
		close(done)
	}
}

func okAnswer(text, finish string) string {
	b, _ := json.Marshal(map[string]any{
		"candidates": []any{map[string]any{
			"content":      map[string]any{"role": "model", "parts": []any{map[string]any{"text": text}}},
			"finishReason": finish,
		}},
		"usageMetadata": map[string]any{
			"promptTokenCount": 812, "candidatesTokenCount": 143, "thoughtsTokenCount": 57, "totalTokenCount": 1012,
		},
		"modelVersion": "gemini-3.6-flash",
	})
	return string(b)
}

func overloaded(w http.ResponseWriter) {
	w.WriteHeader(http.StatusServiceUnavailable)
	io.WriteString(w, `{"error":{"code":503,"message":"This model is currently experiencing high demand.","status":"UNAVAILABLE"}}`)
}

// waitOrDone simula a Gemini tardando d (termina antes si se cancela).
func waitOrDone(r *http.Request, d time.Duration) {
	select {
	case <-r.Context().Done():
	case <-time.After(d):
	}
}

func samplePrepared(t *testing.T) PreparedNoteTutor {
	p, err := PrepareNoteTutor(model.NoteTutorRequest{
		NoteID:      "nota-1",
		NoteTitle:   "Integrales",
		NoteContent: "Contenido del apunte " + secretNote,
		History: []model.NoteTutorTurn{
			{Role: "user", Content: "primera"},
			{Role: "assistant", Content: "respuesta 1"},
		},
		Question: "seguimiento " + secretQuestion,
	}, DefaultNoteTutorLimits())
	if err != nil {
		t.Fatal(err)
	}
	return p
}

// 1. La petición lleva thinkingLevel "low" y el resto del contrato.
func TestGeminiNoteTutor_PeticionMultiTurnoConThinkingLow(t *testing.T) {
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		if r.URL.Query().Get("key") != "" || strings.Contains(r.URL.String(), fakeKey) {
			t.Error("la API key no debe viajar en la URL")
		}
		if r.Header.Get("x-goog-api-key") != fakeKey {
			t.Error("falta la cabecera x-goog-api-key")
		}
		if !strings.HasSuffix(r.URL.Path, "/v1beta/models/modelo-test:generateContent") {
			t.Errorf("ruta inesperada %s", r.URL.Path)
		}
		var raw map[string]any
		if err := json.Unmarshal(body, &raw); err != nil {
			t.Fatal(err)
		}
		gen := raw["generationConfig"].(map[string]any)
		tc, ok := gen["thinkingConfig"].(map[string]any)
		if !ok || tc["thinkingLevel"] != "low" {
			t.Errorf("generationConfig.thinkingConfig.thinkingLevel debe ser \"low\": %v", gen)
		}
		if _, ok := tc["thinkingBudget"]; ok {
			t.Error("no debe enviarse thinkingBudget junto a thinkingLevel (400)")
		}
		var req geminiChatRequest
		_ = json.Unmarshal(body, &req)
		if req.SystemInstruction == nil || !strings.Contains(req.SystemInstruction.Parts[0].Text, "Contenido del apunte") {
			t.Error("el apunte debe ir en la instrucción de sistema")
		}
		roles := []string{}
		for _, c := range req.Contents {
			roles = append(roles, c.Role)
		}
		if strings.Join(roles, ",") != "user,model,user" {
			t.Errorf("contenidos inesperados: %v", roles)
		}
		if req.GenerationConfig.MaxOutputTokens != 1536 {
			t.Errorf("maxOutputTokens=%d", req.GenerationConfig.MaxOutputTokens)
		}
		io.WriteString(w, okAnswer("Respuesta basada en el apunte", "STOP"))
	})
	resp, err := s.NoteTutor(context.Background(), samplePrepared(t))
	if err != nil {
		t.Fatal(err)
	}
	if resp.Answer != "Respuesta basada en el apunte" || resp.Provider != "gemini" || resp.HistoryTurnsUsed != 1 || resp.AnswerTruncated {
		t.Fatalf("respuesta inesperada %+v", resp)
	}
	if atomic.LoadInt32(calls) != 1 {
		t.Fatalf("llamadas=%d", atomic.LoadInt32(calls))
	}
}

func TestBuildGeminiTutorRequest_NivelesDePensamiento(t *testing.T) {
	p := samplePrepared(t)
	for level, want := range map[string]string{"": "low", "low": "low", "minimal": "minimal", "HIGH": "high", "inventado": "low"} {
		req := buildGeminiTutorRequest(p, 100, level)
		if req.GenerationConfig.ThinkingConfig == nil || req.GenerationConfig.ThinkingConfig.ThinkingLevel != want {
			t.Errorf("nivel %q: obtuve %+v, esperaba %q", level, req.GenerationConfig.ThinkingConfig, want)
		}
	}
	if req := buildGeminiTutorRequest(p, 100, "default"); req.GenerationConfig.ThinkingConfig != nil {
		t.Error(`"default" no debe enviar thinkingConfig`)
	}
	raw, _ := json.Marshal(buildGeminiTutorRequest(p, 100, "default"))
	if strings.Contains(string(raw), "thinkingConfig") {
		t.Error("thinkingConfig debe omitirse del JSON con \"default\"")
	}
}

// 2 y 3. Defaults de tiempo cuando la configuración viene vacía.
func TestTutorTimings_Defaults(t *testing.T) {
	s := NewGeminiAIService(&config.Config{})
	attempt, total, backoff, minRetry := s.tutorTimings()
	if attempt != 35*time.Second || total != 41*time.Second || backoff != time.Second || minRetry != 10*time.Second {
		t.Fatalf("defaults: intento=%s total=%s espera=%s minimo=%s", attempt, total, backoff, minRetry)
	}
	s = NewGeminiAIService(&config.Config{NoteTutorTimeout: time.Minute, NoteTutorTotalTimeout: 41 * time.Second})
	if a, _, _, _ := s.tutorTimings(); a != 41*time.Second {
		t.Fatalf("el intento no puede superar el presupuesto total: %s", a)
	}
}

// 4 y 12. Éxito: se procesa y se registran métricas y versión de modelo.
func TestGeminiNoteTutor_ExitoRegistraMetricas(t *testing.T) {
	logs := captureLogs(t)
	s, _ := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		io.WriteString(w, okAnswer(secretAnswerText, "STOP"))
	})
	if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); err != nil {
		t.Fatal(err)
	}
	out := logs()
	for _, want := range []string{
		"note=nota-1", "intento=1", "resultado=exito", "estado=200", "duracion_ms=",
		"modelo_configurado=modelo-test", "modelo_respuesta=gemini-3.6-flash", "finish=STOP",
		"tokens_prompt=812", "tokens_respuesta=143", "tokens_pensamiento=57", "tokens_total=1012",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("falta %q en el log:\n%s", want, out)
		}
	}
}

// 5. Un 503 permite un único reintento si queda tiempo.
func TestGeminiNoteTutor_503LuegoExito(t *testing.T) {
	logs := captureLogs(t)
	var n int32
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		if atomic.AddInt32(&n, 1) == 1 {
			overloaded(w)
			return
		}
		io.WriteString(w, okAnswer("ok", "MAX_TOKENS"))
	})
	resp, err := s.NoteTutor(context.Background(), samplePrepared(t))
	if err != nil || resp.Answer != "ok" || !resp.AnswerTruncated || atomic.LoadInt32(calls) != 2 {
		t.Fatalf("resp=%+v err=%v llamadas=%d", resp, err, atomic.LoadInt32(calls))
	}
	out := logs()
	if !strings.Contains(out, "intento=1 resultado=alta_demanda estado=503") || !strings.Contains(out, "intento=2 resultado=exito") {
		t.Fatalf("log por intento inesperado:\n%s", out)
	}
}

// 6. Dos 503: como máximo dos intentos y error de alta demanda (no timeout).
func TestGeminiNoteTutor_Dos503(t *testing.T) {
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) { overloaded(w) })
	_, err := s.NoteTutor(context.Background(), samplePrepared(t))
	if !errors.Is(err, ErrTutorOverloaded) || errors.Is(err, ErrTutorTimeout) {
		t.Fatalf("esperaba ErrTutorOverloaded, obtuve %v", err)
	}
	if atomic.LoadInt32(calls) != 2 {
		t.Fatalf("máximo dos intentos, llamadas=%d", atomic.LoadInt32(calls))
	}
}

// 7. Un timeout no se reintenta. Tiempos holgados para -race y carga: el
// intento dura 500 ms dentro de un presupuesto de 5 s; si el código
// reintentara, habría un segundo request y el total pasaría de 1 s.
func TestGeminiNoteTutor_TimeoutSinReintento(t *testing.T) {
	logs := captureLogs(t)
	serverSawCancel := make(chan struct{})
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		blockUntilCanceled(r, nil, serverSawCancel)
	})
	s.cfg.NoteTutorTimeout = 500 * time.Millisecond
	s.cfg.NoteTutorTotalTimeout = 5 * time.Second

	start := time.Now()
	_, err := s.NoteTutor(context.Background(), samplePrepared(t))
	elapsed := time.Since(start)

	if !errors.Is(err, ErrTutorTimeout) {
		t.Fatalf("esperaba ErrTutorTimeout, obtuve %v (duración %s)\n%s", err, elapsed, logs())
	}
	if n := atomic.LoadInt32(calls); n != 1 {
		t.Fatalf("un timeout no se reintenta: llamadas=%d (duración %s)", n, elapsed)
	}
	// Corta en el timeout del intento (≥500 ms) y muy por debajo del
	// presupuesto total (5 s), que es lo que llegaría a gastar un reintento.
	if elapsed < 450*time.Millisecond || elapsed > 4*time.Second {
		t.Fatalf("duración fuera de lo esperado para un único intento de 500 ms: %s", elapsed)
	}
	select {
	case <-serverSawCancel:
	case <-time.After(5 * time.Second):
		t.Fatal("el servidor nunca vio la cancelación de la petición")
	}
	out := logs()
	var attemptLine string
	for _, l := range strings.Split(out, "\n") {
		if strings.HasPrefix(l, "tutor: note=") && strings.Contains(l, " intento=1 ") {
			attemptLine = l
		}
	}
	if attemptLine == "" || !strings.Contains(attemptLine, " resultado=timeout ") || !strings.Contains(attemptLine, " estado=0 ") {
		t.Fatalf("la línea del intento debe registrar el timeout:\n%s", out)
	}
	if strings.Contains(out, "intento=2") {
		t.Fatalf("no debe registrarse un segundo intento:\n%s", out)
	}
}

// 8. Un error de red no se reintenta.
func TestGeminiNoteTutor_ErrorDeRedSinReintento(t *testing.T) {
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		hj, ok := w.(http.Hijacker)
		if !ok {
			t.Fatal("sin hijacker")
		}
		conn, _, _ := hj.Hijack()
		conn.Close() // corta la conexión sin responder
	})
	_, err := s.NoteTutor(context.Background(), samplePrepared(t))
	if !errors.Is(err, ErrTutorUnavailable) {
		t.Fatalf("esperaba ErrTutorUnavailable (red), obtuve %v", err)
	}
	if atomic.LoadInt32(calls) != 1 {
		t.Fatalf("un error de red no se reintenta, llamadas=%d", atomic.LoadInt32(calls))
	}
}

// 9. La cancelación del llamante detiene la operación sin reintentar. El
// intento dura 5 s: solo la cancelación puede terminarlo antes.
func TestGeminiNoteTutor_CancelacionDelContexto(t *testing.T) {
	received := make(chan struct{}, 1)
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		blockUntilCanceled(r, received, nil)
	})
	s.cfg.NoteTutorTimeout = 5 * time.Second
	s.cfg.NoteTutorTotalTimeout = 6 * time.Second
	ctx, cancel := context.WithCancel(context.Background())
	go func() {
		<-received // cancela cuando la petición ya está en el servidor
		cancel()
	}()
	start := time.Now()
	_, err := s.NoteTutor(ctx, samplePrepared(t))
	if !errors.Is(err, ErrTutorCanceled) {
		t.Fatalf("esperaba ErrTutorCanceled, obtuve %v", err)
	}
	if n := atomic.LoadInt32(calls); n != 1 || time.Since(start) > 3*time.Second {
		t.Fatalf("debía detenerse al cancelar: llamadas=%d duración=%s", n, time.Since(start))
	}
	// Cancelado durante la espera previa al reintento tras un 503.
	first := make(chan struct{}, 1)
	s2, calls2 := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		overloaded(w)
		select {
		case first <- struct{}{}:
		default:
		}
	})
	s2.retryBackoff = 5 * time.Second // la cancelación llega durante esta espera
	s2.cfg.NoteTutorTotalTimeout = 20 * time.Second
	ctx2, cancel2 := context.WithCancel(context.Background())
	go func() {
		<-first
		time.Sleep(100 * time.Millisecond) // ya dentro de la espera de 5 s
		cancel2()
	}()
	start = time.Now()
	if _, err := s2.NoteTutor(ctx2, samplePrepared(t)); !errors.Is(err, ErrTutorCanceled) || atomic.LoadInt32(calls2) != 1 {
		t.Fatalf("cancelado en la espera: err=%v llamadas=%d", err, atomic.LoadInt32(calls2))
	}
	if time.Since(start) > 3*time.Second {
		t.Fatalf("la cancelación debe interrumpir la espera de 5 s: %s", time.Since(start))
	}
}

// 10. El presupuesto total nunca se excede: un 503 que deja poco tiempo no
// se reintenta; un reintento se acota al tiempo restante. Escala de segundos
// y margen amplio para -race.
func TestGeminiNoteTutor_PresupuestoTotal(t *testing.T) {
	const total = 2 * time.Second
	const margin = 750 * time.Millisecond
	logs := captureLogs(t)
	// 503 a los ~300 ms: quedan ~1,7 s tras la espera, menos que el mínimo
	// útil configurado (1,9 s) → no se reintenta.
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		waitOrDone(r, 300*time.Millisecond)
		overloaded(w)
	})
	s.cfg.NoteTutorTimeout, s.cfg.NoteTutorTotalTimeout = 1500*time.Millisecond, total
	s.minRetryWindow = 1900 * time.Millisecond
	start := time.Now()
	_, err := s.NoteTutor(context.Background(), samplePrepared(t))
	if !errors.Is(err, ErrTutorOverloaded) || atomic.LoadInt32(calls) != 1 {
		t.Fatalf("sin tiempo útil no se reintenta: err=%v llamadas=%d", err, atomic.LoadInt32(calls))
	}
	if !strings.Contains(logs(), "reintento=omitido motivo=presupuesto_insuficiente") {
		t.Fatal("debe registrar que el reintento se omitió")
	}
	if el := time.Since(start); el > total+margin {
		t.Fatalf("superó el presupuesto total: %s", el)
	}

	// 503 rápido y segundo intento que no responde: el segundo se acota al
	// tiempo restante (no a sus 1,5 s completos si no quedan) y el total no
	// supera el presupuesto.
	var n int32
	s2, calls2 := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		if atomic.AddInt32(&n, 1) == 1 {
			waitOrDone(r, 600*time.Millisecond)
			overloaded(w)
			return
		}
		blockUntilCanceled(r, nil, nil)
	})
	s2.cfg.NoteTutorTimeout, s2.cfg.NoteTutorTotalTimeout = 1500*time.Millisecond, total
	s2.minRetryWindow = 100 * time.Millisecond
	start = time.Now()
	_, err = s2.NoteTutor(context.Background(), samplePrepared(t))
	el := time.Since(start)
	if atomic.LoadInt32(calls2) != 2 {
		t.Fatalf("esperaba 2 intentos, hubo %d", atomic.LoadInt32(calls2))
	}
	if el > total+margin || el < total-margin {
		t.Fatalf("el segundo intento debía acotarse al presupuesto (%s): duró %s", total, el)
	}
	if !errors.Is(err, ErrTutorOverloaded) {
		t.Fatalf("503 + timeout debe informarse como alta demanda, obtuve %v", err)
	}
}

// 11. 503 y 504 quedan diferenciados; 429 y 5xx no se reintentan.
func TestGeminiNoteTutor_ErroresSinReintento(t *testing.T) {
	cases := []struct {
		name   string
		status int
		body   string
		want   error
	}{
		{"400", http.StatusBadRequest, `{"error":{"code":400,"message":"API key not valid. key=` + fakeKey + `"}}`, ErrTutorProvider},
		{"429 cuota de la clave", http.StatusTooManyRequests, `{"error":{"code":429,"message":"quota"}}`, ErrTutorUnavailable},
		{"500", http.StatusInternalServerError, `{}`, ErrTutorUnavailable},
		{"bloqueado", http.StatusOK, `{"promptFeedback":{"blockReason":"SAFETY"}}`, ErrTutorProvider},
		{"sin candidatos", http.StatusOK, `{"candidates":[]}`, ErrTutorProvider},
		{"texto vacío", http.StatusOK, okAnswer("  ", "SAFETY"), ErrTutorProvider},
		{"no JSON", http.StatusOK, `<html>`, ErrTutorProvider},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			logs := captureLogs(t)
			s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
				w.WriteHeader(tc.status)
				io.WriteString(w, tc.body)
			})
			_, err := s.NoteTutor(context.Background(), samplePrepared(t))
			if !errors.Is(err, tc.want) || errors.Is(err, ErrTutorOverloaded) || errors.Is(err, ErrTutorTimeout) {
				t.Fatalf("esperaba %v, obtuve %v", tc.want, err)
			}
			if strings.Contains(err.Error(), fakeKey) || strings.Contains(logs(), fakeKey) {
				t.Fatal("ni el error ni el log deben contener la API key")
			}
			if atomic.LoadInt32(calls) != 1 {
				t.Fatalf("no debe reintentar, llamadas=%d", atomic.LoadInt32(calls))
			}
		})
	}
}

// 13. Ningún log contiene datos sensibles (clave, apunte, pregunta, respuesta).
func TestGeminiNoteTutor_LogsSinDatosSensibles(t *testing.T) {
	logs := captureLogs(t)
	var n int32
	s, _ := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		if atomic.AddInt32(&n, 1) == 1 {
			overloaded(w)
			return
		}
		io.WriteString(w, okAnswer(secretAnswerText, "STOP"))
	})
	if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); err != nil {
		t.Fatal(err)
	}
	out := logs()
	for _, secret := range []string{fakeKey, secretNote, secretQuestion, secretAnswerText} {
		if strings.Contains(out, secret) {
			t.Fatalf("el log contiene un dato sensible (%s):\n%s", secret, out)
		}
	}
}

func TestGeminiNoteTutor_IgnoraPartesDePensamiento(t *testing.T) {
	s, _ := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		io.WriteString(w, `{"candidates":[{"content":{"parts":[{"text":"razonamiento interno","thought":true},{"text":"Respuesta final"}]},"finishReason":"STOP"}]}`)
	})
	resp, err := s.NoteTutor(context.Background(), samplePrepared(t))
	if err != nil || resp.Answer != "Respuesta final" {
		t.Fatalf("resp=%q err=%v", resp.Answer, err)
	}
}

// El tutor no usa el rateTracker interno del servicio (compartido por prefijo
// de input en Generate): su cuota se aplica por usuario en el handler.
func TestGeminiNoteTutor_NoConsumeCupoInternoDelServicio(t *testing.T) {
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		io.WriteString(w, okAnswer("ok", "STOP"))
	})
	for i := 0; i < 12; i++ { // GeminiRateLimit = 5
		if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); err != nil {
			t.Fatalf("llamada %d: %v", i+1, err)
		}
	}
	if atomic.LoadInt32(calls) != 12 || len(s.rateLimiter.store) != 0 {
		t.Fatalf("el tutor no debe tocar el rateTracker interno: llamadas=%d claves=%d", atomic.LoadInt32(calls), len(s.rateLimiter.store))
	}
}

func TestGeminiNoteTutor_SinClave(t *testing.T) {
	s := NewGeminiAIService(&config.Config{})
	if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); !errors.Is(err, ErrTutorUnavailable) {
		t.Fatalf("sin clave debe ser no disponible: %v", err)
	}
}

// Con AI_NOTE_TUTOR_THINKING_LEVEL=default, NoteTutor() envía la petición SIN
// thinkingConfig (ni el texto "default"): Gemini aplica su nivel por defecto.
func TestGeminiNoteTutor_ThinkingDefaultOmiteThinkingConfig(t *testing.T) {
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		var raw map[string]any
		if err := json.Unmarshal(body, &raw); err != nil {
			t.Fatal(err)
		}
		gen, ok := raw["generationConfig"].(map[string]any)
		if !ok {
			t.Fatal("falta generationConfig")
		}
		if _, present := gen["thinkingConfig"]; present {
			t.Errorf("con \"default\" no debe enviarse thinkingConfig: %v", gen)
		}
		if strings.Contains(string(body), `"default"`) || strings.Contains(string(body), "thinkingLevel") {
			t.Errorf("la petición no debe contener thinkingLevel ni el texto \"default\": %s", gen)
		}
		if gen["maxOutputTokens"] != float64(1536) {
			t.Errorf("el resto de generationConfig debe mantenerse: %v", gen)
		}
		io.WriteString(w, okAnswer("ok", "STOP"))
	})
	s.cfg.NoteTutorThinkingLevel = "default"
	resp, err := s.NoteTutor(context.Background(), samplePrepared(t))
	if err != nil || resp.Answer != "ok" || atomic.LoadInt32(calls) != 1 {
		t.Fatalf("resp=%+v err=%v llamadas=%d", resp, err, atomic.LoadInt32(calls))
	}
}
