package service

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"maps"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/kurovoxx/tallerintegracion3/back/social/internal/repository"
)

func fcmServer(t *testing.T, status int, body string, check func(*http.Request)) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if check != nil {
			check(r)
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		_, _ = w.Write([]byte(body))
	}))
	t.Cleanup(srv.Close)
	return srv
}

func TestPushSend_RespuestasFCM(t *testing.T) {
	cases := []struct {
		name           string
		status         int
		body           string
		retry, invalid bool
	}{
		{"entregado", 200, `{"name":"projects/p/messages/1"}`, false, false},
		{"token dado de baja", 404, `{"error":{"details":[{"errorCode":"UNREGISTERED"}]}}`, false, true},
		{"mensaje rechazado", 400, `{"error":{"details":[{"errorCode":"INVALID_ARGUMENT"}]}}`, false, false},
		{"cuota", 429, `{}`, true, false},
		{"fallo temporal", 503, `no json`, true, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			srv := fcmServer(t, tc.status, tc.body, nil)
			s := &PushService{client: srv.Client(), endpoint: srv.URL}
			retry, invalid := s.send(context.Background(), &repository.PushJob{ID: "j", Token: "tok"})
			if retry != tc.retry || invalid != tc.invalid {
				t.Fatalf("retry=%v invalid=%v, se esperaba %v/%v", retry, invalid, tc.retry, tc.invalid)
			}
		})
	}
}

func TestPushSend_SinConexionReintenta(t *testing.T) {
	srv := fcmServer(t, 200, `{}`, nil)
	s := &PushService{client: srv.Client(), endpoint: srv.URL}
	srv.Close()
	if retry, invalid := s.send(context.Background(), &repository.PushJob{ID: "j"}); !retry || invalid {
		t.Fatalf("un fallo de red debe reintentarse: retry=%v invalid=%v", retry, invalid)
	}
}

func TestPushSend_Contenido(t *testing.T) {
	for invitation, want := range map[bool]struct {
		body string
		data map[string]string
	}{
		false: {"Tienes una nueva reunión de grupo.", map[string]string{"screen": "inbox", "meeting_id": "m-1", "starts_at": "1893456000123"}},
		true:  {"Tienes una invitación a un grupo.", map[string]string{"screen": "inbox"}},
	} {
		var got struct {
			Message struct {
				Token        string
				Notification struct{ Title, Body string }
				Data         map[string]string
				Android      struct {
					Notification struct {
						ChannelID string `json:"channel_id"`
						Tag       string
					}
				}
			}
		}
		srv := fcmServer(t, 200, `{}`, func(r *http.Request) { _ = json.NewDecoder(r.Body).Decode(&got) })
		s := &PushService{client: srv.Client(), endpoint: srv.URL}
		s.send(context.Background(), &repository.PushJob{ID: "job-1", User: "u", Token: "tok", Invitation: invitation, MeetingID: "m-1", StartsAt: 1893456000123})
		m := got.Message
		if m.Token != "tok" || m.Notification.Body != want.body || !maps.Equal(m.Data, want.data) {
			t.Fatalf("mensaje inesperado: %+v", m)
		}
		// El canal debe coincidir con el que crea la app; el tag evita duplicados al reintentar.
		if m.Android.Notification.ChannelID != "social" || m.Android.Notification.Tag != "job-1" {
			t.Fatalf("configuración Android inesperada: %+v", m.Android)
		}
	}
}

func TestNewPushService_CuentaDeServicio(t *testing.T) {
	if _, err := NewPushService(repository.PushRepository{}, "p", "{"); err == nil {
		t.Fatal("un JSON inválido debe desactivar el push con error")
	}
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	der, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	auth := fcmServer(t, 200, `{"access_token":"acceso","token_type":"Bearer","expires_in":3600}`, nil)
	credentials, _ := json.Marshal(map[string]string{
		"type": "service_account", "client_email": "push@example.test", "token_uri": auth.URL,
		"private_key": string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})),
	})
	s, err := NewPushService(repository.PushRepository{}, "mi-proyecto", string(credentials))
	if err != nil {
		t.Fatal(err)
	}
	if s.endpoint != "https://fcm.googleapis.com/v1/projects/mi-proyecto/messages:send" {
		t.Fatalf("endpoint inesperado: %s", s.endpoint)
	}
	var bearer string
	fcm := fcmServer(t, 200, `{}`, func(r *http.Request) { bearer = r.Header.Get("Authorization") })
	s.endpoint = fcm.URL
	if retry, invalid := s.send(context.Background(), &repository.PushJob{ID: "j"}); retry || invalid || bearer != "Bearer acceso" {
		t.Fatalf("retry=%v invalid=%v auth=%q", retry, invalid, bearer)
	}
}
