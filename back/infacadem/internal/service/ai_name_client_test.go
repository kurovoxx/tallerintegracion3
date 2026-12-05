package service

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestHTTPSubjectNameAIForwardsUserTokenAndParsesOutput(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/ai/generate" || r.Method != http.MethodPost {
			t.Errorf("ruta inesperada %s %s", r.Method, r.URL.Path)
		}
		if r.Header.Get("Authorization") != "Bearer user-jwt" {
			t.Errorf("Authorization = %q", r.Header.Get("Authorization"))
		}
		var body map[string]string
		_ = json.NewDecoder(r.Body).Decode(&body)
		if !strings.HasSuffix(body["input"], "calc diferencial") || body["operation"] != "subject-name" {
			t.Errorf("payload = %v", body)
		}
		_ = json.NewEncoder(w).Encode(map[string]string{"output": "Cálculo Diferencial"})
	}))
	defer srv.Close()

	got, err := NewHTTPSubjectNameAI(srv.URL+"/", nil).SuggestSubjectName(context.Background(), "Bearer user-jwt", "calc diferencial")
	if err != nil || got != "Cálculo Diferencial" {
		t.Fatalf("got %q err %v", got, err)
	}
}

func TestHTTPSubjectNameAIErrors(t *testing.T) {
	failing := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusTooManyRequests)
	}))
	defer failing.Close()
	if _, err := NewHTTPSubjectNameAI(failing.URL, nil).SuggestSubjectName(context.Background(), "", "x"); err == nil {
		t.Fatal("un status != 200 debe ser error")
	}

	slow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-r.Context().Done():
		case <-time.After(2 * time.Second):
		}
	}))
	defer slow.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	if _, err := NewHTTPSubjectNameAI(slow.URL, nil).SuggestSubjectName(ctx, "", "x"); err == nil {
		t.Fatal("el timeout del contexto debe cortar la llamada")
	}
}
