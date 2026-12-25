package service

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log"
	"net/http"
	"net/url"
	"strconv"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/social/internal/repository"
	"golang.org/x/oauth2"
	"golang.org/x/oauth2/google"
)

type PushService struct {
	Repo     repository.PushRepository
	client   *http.Client
	endpoint string
}

const fcmScope = "https://www.googleapis.com/auth/firebase.messaging"

// NewPushService usa el JSON de la cuenta de servicio (credentials) o, si está
// vacío, las credenciales por defecto (GOOGLE_APPLICATION_CREDENTIALS).
func NewPushService(repo repository.PushRepository, project, credentials string) (*PushService, error) {
	ctx := context.WithValue(context.Background(), oauth2.HTTPClient, &http.Client{Timeout: 15 * time.Second})
	var client *http.Client
	if credentials != "" {
		account, err := google.JWTConfigFromJSON([]byte(credentials), fcmScope)
		if err != nil {
			return nil, err
		}
		client = account.Client(ctx)
	} else {
		var err error
		if client, err = google.DefaultClient(ctx, fcmScope); err != nil {
			return nil, err
		}
	}
	client.Timeout = 20 * time.Second
	return &PushService{repo, client, "https://fcm.googleapis.com/v1/projects/" + url.PathEscape(project) + "/messages:send"}, nil
}

func (s *PushService) Run(ctx context.Context) {
	for ctx.Err() == nil {
		j, err := s.Repo.Claim(ctx)
		if err == nil && j != nil {
			retry, invalid := false, false
			if j.Active {
				retry, invalid = s.send(ctx, j)
			}
			if invalid {
				err = s.Repo.Remove(ctx, j.User, j.Token)
			}
			if err == nil {
				err = s.Repo.Finish(ctx, j, retry)
			}
			if err == nil {
				continue
			}
		}
		if err != nil {
			log.Print("FCM: error en cola de notificaciones, comprobar migración 012")
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(3 * time.Second):
		}
	}
}

// El sistema operativo muestra notification aunque Flutter no esté ejecutándose.
// No se incluyen títulos privados, enlaces ni datos de los integrantes. Con el ID
// y la hora de la reunión la app programa el recordatorio sin tener que abrirse.
func (s *PushService) send(ctx context.Context, j *repository.PushJob) (retry, invalid bool) {
	body := "Tienes una nueva reunión de grupo."
	data := map[string]string{"screen": "inbox"}
	if j.Invitation {
		body = "Tienes una invitación a un grupo."
	} else {
		data["meeting_id"] = j.MeetingID
		data["starts_at"] = strconv.FormatInt(j.StartsAt, 10)
	}
	payload, _ := json.Marshal(map[string]any{"message": map[string]any{
		"token": j.Token, "notification": map[string]string{"title": "Sigma Academy", "body": body},
		"data":    data,
		"android": map[string]any{"priority": "high", "ttl": "86400s", "notification": map[string]string{"channel_id": "social", "icon": "ic_notification", "tag": j.ID}},
		"apns":    map[string]any{"headers": map[string]string{"apns-collapse-id": j.ID}, "payload": map[string]any{"aps": map[string]any{"sound": "default", "content-available": 1}}},
	}})
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.endpoint, bytes.NewReader(payload))
	if err != nil {
		return false, false
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := s.client.Do(req)
	if err != nil {
		log.Print("FCM: error de conexión o autenticación")
		return true, false
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusOK {
		return false, false
	}
	var result struct {
		Error struct{ Details []struct{ ErrorCode string } }
	}
	_ = json.NewDecoder(io.LimitReader(resp.Body, 16384)).Decode(&result)
	for _, detail := range result.Error.Details {
		if detail.ErrorCode == "UNREGISTERED" {
			return false, true
		}
	}
	log.Printf("FCM: envío rechazado (HTTP %d)", resp.StatusCode)
	return resp.StatusCode >= 500 || resp.StatusCode == 429 || resp.StatusCode == 408, false
}
