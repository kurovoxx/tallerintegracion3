package service

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/config"
	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/model"
)

// Todas las pruebas usan un servidor HTTP falso: ninguna llama a Gemini.

const fakeKey = "clave-de-prueba-no-real"

func newFakeGemini(t *testing.T, handler func(w http.ResponseWriter, r *http.Request, body []byte)) (*GeminiAIService, *int32) {
	t.Helper()
	var calls int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&calls, 1)
		body, _ := io.ReadAll(r.Body)
		handler(w, r, body)
	}))
	t.Cleanup(srv.Close)
	cfg := &config.Config{
		GeminiAPIKey:             fakeKey,
		GeminiModel:              "modelo-test",
		GeminiRateLimit:          5,
		NoteTutorMaxOutputTokens: 1536,
		NoteTutorTimeout:         2 * time.Second,
	}
	s := NewGeminiAIService(cfg)
	s.baseURL = srv.URL
	return s, &calls
}

func okAnswer(text, finish string) string {
	b, _ := json.Marshal(map[string]any{"candidates": []any{map[string]any{
		"content":      map[string]any{"role": "model", "parts": []any{map[string]any{"text": text}}},
		"finishReason": finish,
	}}})
	return string(b)
}

func samplePrepared(t *testing.T) PreparedNoteTutor {
	p, err := PrepareNoteTutor(model.NoteTutorRequest{
		NoteTitle:   "Integrales",
		NoteContent: "Contenido del apunte",
		History: []model.NoteTutorTurn{
			{Role: "user", Content: "primera"},
			{Role: "assistant", Content: "respuesta 1"},
		},
		Question: "seguimiento",
	}, DefaultNoteTutorLimits())
	if err != nil {
		t.Fatal(err)
	}
	return p
}

func TestGeminiNoteTutor_PeticionMultiTurno(t *testing.T) {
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
		var req geminiChatRequest
		if err := json.Unmarshal(body, &req); err != nil {
			t.Fatal(err)
		}
		if req.SystemInstruction == nil || !strings.Contains(req.SystemInstruction.Parts[0].Text, "Contenido del apunte") {
			t.Error("el apunte debe ir en la instrucción de sistema")
		}
		roles := []string{}
		for _, c := range req.Contents {
			roles = append(roles, c.Role)
		}
		if strings.Join(roles, ",") != "user,model,user" || req.Contents[2].Parts[0].Text != "seguimiento" {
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
	if *calls != 1 {
		t.Fatalf("llamadas=%d", *calls)
	}
}

func TestGeminiNoteTutor_ReintentoUnicoEn503(t *testing.T) {
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		w.WriteHeader(http.StatusServiceUnavailable)
		io.WriteString(w, `{"error":{"code":503,"message":"overloaded"}}`)
	})
	_, err := s.NoteTutor(context.Background(), samplePrepared(t))
	if !errors.Is(err, ErrTutorUnavailable) {
		t.Fatalf("esperaba ErrTutorUnavailable, obtuve %v", err)
	}
	if *calls != 2 {
		t.Fatalf("debe hacer exactamente 1 reintento, llamadas=%d", *calls)
	}
}

func TestGeminiNoteTutor_429LuegoOK(t *testing.T) {
	var n int32
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		if atomic.AddInt32(&n, 1) == 1 {
			w.WriteHeader(http.StatusTooManyRequests)
			return
		}
		io.WriteString(w, okAnswer("ok", "MAX_TOKENS"))
	})
	resp, err := s.NoteTutor(context.Background(), samplePrepared(t))
	if err != nil || resp.Answer != "ok" || !resp.AnswerTruncated || *calls != 2 {
		t.Fatalf("resp=%+v err=%v llamadas=%d", resp, err, *calls)
	}
}

func TestGeminiNoteTutor_ErroresSinReintento(t *testing.T) {
	cases := []struct {
		name   string
		status int
		body   string
		want   error
	}{
		{"400", http.StatusBadRequest, `{"error":{"code":400,"message":"API key not valid. key=` + fakeKey + `"}}`, ErrTutorProvider},
		{"500", http.StatusInternalServerError, `{}`, ErrTutorUnavailable},
		{"bloqueado", http.StatusOK, `{"promptFeedback":{"blockReason":"SAFETY"}}`, ErrTutorProvider},
		{"sin candidatos", http.StatusOK, `{"candidates":[]}`, ErrTutorProvider},
		{"texto vacío", http.StatusOK, okAnswer("  ", "SAFETY"), ErrTutorProvider},
		{"no JSON", http.StatusOK, `<html>`, ErrTutorProvider},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
				w.WriteHeader(tc.status)
				io.WriteString(w, tc.body)
			})
			_, err := s.NoteTutor(context.Background(), samplePrepared(t))
			if !errors.Is(err, tc.want) {
				t.Fatalf("esperaba %v, obtuve %v", tc.want, err)
			}
			if strings.Contains(err.Error(), fakeKey) {
				t.Fatal("el error no debe contener la API key")
			}
			if *calls != 1 {
				t.Fatalf("no debe reintentar, llamadas=%d", *calls)
			}
		})
	}
}

func TestGeminiNoteTutor_TimeoutSinReintento(t *testing.T) {
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		select {
		case <-r.Context().Done():
		case <-time.After(3 * time.Second):
		}
	})
	s.cfg.NoteTutorTimeout = 200 * time.Millisecond
	start := time.Now()
	_, err := s.NoteTutor(context.Background(), samplePrepared(t))
	if !errors.Is(err, ErrTutorTimeout) {
		t.Fatalf("esperaba ErrTutorTimeout, obtuve %v", err)
	}
	if *calls != 1 || time.Since(start) > 2*time.Second {
		t.Fatalf("un timeout no se reintenta: llamadas=%d duración=%s", *calls, time.Since(start))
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
	if *calls != 12 || len(s.rateLimiter.store) != 0 {
		t.Fatalf("el tutor no debe tocar el rateTracker interno: llamadas=%d claves=%d", *calls, len(s.rateLimiter.store))
	}
}

func TestGeminiNoteTutor_SinClave(t *testing.T) {
	s := NewGeminiAIService(&config.Config{})
	if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); !errors.Is(err, ErrTutorUnavailable) {
		t.Fatalf("sin clave debe ser no disponible: %v", err)
	}
}
