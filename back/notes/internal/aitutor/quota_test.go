package aitutor

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestHTTPClientQuota(t *testing.T) {
	var gotAuth, gotKey, gotPath string
	body := `{"limit":20,"remaining":19,"retry_after_seconds":0,"next_slot_seconds":3500,"window_seconds":3600}`
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotAuth, gotKey, gotPath = r.Header.Get("Authorization"), r.Header.Get("X-Internal-Key"), r.Method+" "+r.URL.Path
		_, _ = w.Write([]byte(body))
	}))
	defer srv.Close()
	c := NewHTTPClient(srv.URL, "clave", 2*time.Second)
	q, err := c.Quota(context.Background(), "Bearer jwt-del-usuario")
	if err != nil || q.Limit != 20 || q.Remaining != 19 || q.NextSlotSeconds != 3500 {
		t.Fatalf("%+v %v", q, err)
	}
	if gotAuth != "Bearer jwt-del-usuario" || gotKey != "clave" || gotPath != "GET /ai/note-tutor/quota" {
		t.Fatalf("petición: %q %q %q", gotAuth, gotKey, gotPath)
	}
	// Respuestas no válidas o errores: error, nunca un valor inventado.
	for _, bad := range []string{`{"limit":0,"remaining":0}`, `{"limit":20,"remaining":25}`, `no-json`} {
		body = bad
		if q, err := c.Quota(context.Background(), "Bearer x"); err == nil {
			t.Fatalf("%s debió fallar: %+v", bad, q)
		}
	}
	srv.Config.Handler = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusForbidden) })
	if _, err := c.Quota(context.Background(), "Bearer x"); err == nil {
		t.Fatal("403 debe ser error")
	}
}
