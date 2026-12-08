package aitutor

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestNewHTTPClientSinURL(t *testing.T) {
	if NewHTTPClient("  ", "k", time.Second) != nil {
		t.Fatal("sin URL el tutor queda desactivado (nil)")
	}
}

func TestAskEnviaCabecerasYCuerpo(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/ai/note-tutor" {
			t.Errorf("ruta %s %s", r.Method, r.URL.Path)
		}
		if r.Header.Get("Authorization") != "Bearer tok-usuario" || r.Header.Get("X-Internal-Key") != "clave" {
			t.Error("faltan cabeceras de identidad o clave interna")
		}
		var req Request
		raw, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(raw, &req)
		if req.NoteContent != "apunte" || req.Question != "¿qué?" || len(req.History) != 2 {
			t.Errorf("cuerpo inesperado %+v", req)
		}
		io.WriteString(w, `{"answer":"hola","provider":"mock","remaining":7}`)
	}))
	defer srv.Close()
	c := NewHTTPClient(srv.URL+"/", "clave", time.Second)
	resp, err := c.Ask(context.Background(), "Bearer tok-usuario", Request{NoteContent: "apunte", Question: "¿qué?", History: []Turn{{Role: "user", Content: "a"}, {Role: "assistant", Content: "b"}}})
	if err != nil || resp.Answer != "hola" || resp.Remaining != 7 {
		t.Fatalf("resp=%+v err=%v", resp, err)
	}
}

func TestAskClasificaErrores(t *testing.T) {
	cases := []struct {
		status int
		body   string
		header string
		kind   Kind
		retry  int
	}{
		{429, `{"error":{"code":"rate_limit_exceeded","retry_after_seconds":90}}`, "", KindRateLimited, 90},
		{429, `{}`, "30", KindRateLimited, 30},
		{504, `{}`, "", KindTimeout, 0},
		{503, `{}`, "", KindUnavailable, 0},
		{503, `{"error":{"code":"ai_overloaded"}}`, "", KindUnavailable, 0},
		{502, `{}`, "", KindProvider, 0},
		{400, `{"error":{"code":"question_too_long"}}`, "", KindInvalid, 0},
		{401, `{}`, "", KindUnavailable, 0},
		{403, `{}`, "", KindUnavailable, 0},
		{200, `{"answer":""}`, "", KindProvider, 0},
	}
	for _, tc := range cases {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if tc.header != "" {
				w.Header().Set("Retry-After", tc.header)
			}
			w.WriteHeader(tc.status)
			io.WriteString(w, tc.body)
		}))
		_, err := NewHTTPClient(srv.URL, "k", time.Second).Ask(context.Background(), "Bearer t", Request{})
		srv.Close()
		var e *Error
		if !errors.As(err, &e) || e.Kind != tc.kind || e.RetryAfterSeconds != tc.retry {
			t.Fatalf("status %d: %v", tc.status, err)
		}
	}
}

func TestAskTimeoutYRed(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-r.Context().Done():
		case <-time.After(2 * time.Second):
		}
	}))
	_, err := NewHTTPClient(srv.URL, "k", 100*time.Millisecond).Ask(context.Background(), "Bearer t", Request{})
	srv.Close()
	var e *Error
	if !errors.As(err, &e) || e.Kind != KindTimeout {
		t.Fatalf("timeout: %v", err)
	}
	_, err = NewHTTPClient(srv.URL, "k", time.Second).Ask(context.Background(), "Bearer t", Request{})
	if !errors.As(err, &e) || e.Kind != KindUnavailable {
		t.Fatalf("servidor apagado: %v", err)
	}
}
