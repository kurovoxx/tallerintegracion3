// Package aitutor es el cliente de Notes hacia el microservicio de IA para el
// tutor de apuntes (5_4_3): POST {AI_SERVICE_URL}/ai/note-tutor.
//
// Notes ya validó permisos y leyó el apunte de Drive; aquí solo se envía el
// contenido reenviando el JWT del usuario (identidad para la cuota individual
// en el servicio de IA) y X-Internal-Key (el endpoint solo acepta a Notes).
package aitutor

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// Turn es un mensaje previo de la conversación.
type Turn struct {
	Role    string `json:"role"` // user | assistant
	Content string `json:"content"`
	// UsedAttachments (solo respuestas del tutor): archivos que esa respuesta
	// leyó en su momento («Imagen 1 «x.png»»). Su contenido NO viaja en este
	// turno: la IA lo indica al modelo para que no asuma que aún los ve.
	UsedAttachments []string `json:"used_attachments,omitempty"`
}

// Request es el contrato interno Notes → AI.
type Request struct {
	NoteID            string `json:"note_id"`
	NoteTitle         string `json:"note_title"`
	NoteContent       string `json:"note_content"`
	ContentTruncated  bool   `json:"content_truncated"`
	ContentTotalChars int    `json:"content_total_chars"`
	History           []Turn `json:"history"`
	Question          string `json:"question"`
	// Attachments: PDF e imágenes del apunte que la pregunta necesita, ya
	// validados por Notes (solo con consentimiento vigente). Data viaja en
	// base64 dentro del JSON.
	Attachments []Attachment `json:"attachments,omitempty"`
	// AttachmentManifest: los demás adjuntos del apunte (no enviados) con su
	// estado, para que el tutor no afirme haber leído lo que no recibió.
	AttachmentManifest []AttachmentManifestEntry `json:"attachment_manifest,omitempty"`
}

// Attachment es un adjunto enviado a la IA.
type Attachment struct {
	Label    string `json:"label"`
	Name     string `json:"name"`
	MimeType string `json:"mime_type"`
	Pages    int    `json:"pages,omitempty"`
	Data     []byte `json:"data"`
}

// AttachmentManifestEntry describe un adjunto que NO se envía.
type AttachmentManifestEntry struct {
	Label    string `json:"label"`
	Name     string `json:"name"`
	MimeType string `json:"mime_type"`
	Status   string `json:"status"`
}

// Response es la respuesta del servicio de IA.
type Response struct {
	Answer            string `json:"answer"`
	Provider          string `json:"provider"`
	ContextTruncated  bool   `json:"context_truncated"`
	ContextChars      int    `json:"context_chars"`
	ContextTotalChars int    `json:"context_total_chars"`
	HistoryTurnsUsed  int    `json:"history_turns_used"`
	AnswerTruncated   bool   `json:"answer_truncated"`
	Remaining         int    `json:"remaining"`
	Limit             int    `json:"limit"`
	// QuotaCost: unidades de cuota consumidas (1, o 2 con adjuntos).
	QuotaCost int `json:"quota_cost"`
}

// Quota: cuota del tutor del usuario del JWT (GET /ai/note-tutor/quota).
type Quota struct {
	Limit             int `json:"limit"`
	Remaining         int `json:"remaining"`
	RetryAfterSeconds int `json:"retry_after_seconds"`
	NextSlotSeconds   int `json:"next_slot_seconds"`
	WindowSeconds     int `json:"window_seconds"`
}

// QuotaClient: consulta de cuota (opcional para no obligar a los dobles de
// prueba de Client a implementarla).
type QuotaClient interface {
	Quota(ctx context.Context, authHeader string) (*Quota, error)
}

// Client permite sustituir el servicio de IA en pruebas.
type Client interface {
	Ask(ctx context.Context, authHeader string, req Request) (*Response, error)
}

// Kind clasifica los errores del servicio de IA.
type Kind int

const (
	KindUnavailable Kind = iota // caído, sin red, mal configurado, 5xx
	KindTimeout                 // no respondió a tiempo
	KindRateLimited             // cuota individual agotada
	KindProvider                // el proveedor no generó respuesta
	KindInvalid                 // la IA rechazó la entrada (400)
)

// Error es un error tipado del servicio de IA, sin detalles sensibles.
type Error struct {
	Kind              Kind
	Code              string // código del servicio de IA, si lo hubo
	Message           string // mensaje del servicio de IA (sin secretos)
	RetryAfterSeconds int
	Status            int
	// Required/Remaining: unidades que pedía la pregunta y las que quedaban
	// (429 por cuota; una pregunta con adjuntos necesita 2).
	Required  int
	Remaining int
}

func (e *Error) Error() string {
	return fmt.Sprintf("aitutor: kind=%d status=%d code=%s", e.Kind, e.Status, e.Code)
}

// HTTPClient implementa Client por HTTP.
type HTTPClient struct {
	baseURL     string
	internalKey string
	http        *http.Client
}

// NewHTTPClient devuelve nil si baseURL está vacía (tutor desactivado).
func NewHTTPClient(baseURL, internalKey string, timeout time.Duration) *HTTPClient {
	baseURL = strings.TrimRight(strings.TrimSpace(baseURL), "/")
	if baseURL == "" {
		return nil
	}
	return &HTTPClient{baseURL: baseURL, internalKey: internalKey, http: &http.Client{Timeout: timeout}}
}

func (c *HTTPClient) Ask(ctx context.Context, authHeader string, req Request) (*Response, error) {
	body, err := json.Marshal(req)
	if err != nil {
		return nil, &Error{Kind: KindUnavailable, Code: "marshal"}
	}
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost, c.baseURL+"/ai/note-tutor", bytes.NewReader(body))
	if err != nil {
		return nil, &Error{Kind: KindUnavailable, Code: "request"}
	}
	httpReq.Header.Set("Content-Type", "application/json")
	httpReq.Header.Set("Authorization", authHeader)
	httpReq.Header.Set("X-Internal-Key", c.internalKey)

	resp, err := c.http.Do(httpReq)
	if err != nil {
		var netErr interface{ Timeout() bool }
		if errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &netErr) && netErr.Timeout()) {
			return nil, &Error{Kind: KindTimeout, Code: "timeout"}
		}
		return nil, &Error{Kind: KindUnavailable, Code: "network"}
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 2<<20))
	if err != nil {
		return nil, &Error{Kind: KindUnavailable, Code: "read", Status: resp.StatusCode}
	}
	if resp.StatusCode == http.StatusOK {
		var out Response
		if err := json.Unmarshal(raw, &out); err != nil || strings.TrimSpace(out.Answer) == "" {
			return nil, &Error{Kind: KindProvider, Code: "invalid_response", Status: resp.StatusCode}
		}
		return &out, nil
	}

	var payload struct {
		Error struct {
			Code              string `json:"code"`
			Message           string `json:"message"`
			RetryAfterSeconds int    `json:"retry_after_seconds"`
			Required          int    `json:"required"`
			Remaining         int    `json:"remaining"`
		} `json:"error"`
	}
	_ = json.Unmarshal(raw, &payload)
	e := &Error{Status: resp.StatusCode, Code: payload.Error.Code, Message: payload.Error.Message}
	switch {
	case resp.StatusCode == http.StatusTooManyRequests:
		e.Kind = KindRateLimited
		e.Required, e.Remaining = payload.Error.Required, payload.Error.Remaining
		e.RetryAfterSeconds = payload.Error.RetryAfterSeconds
		if e.RetryAfterSeconds <= 0 {
			e.RetryAfterSeconds, _ = strconv.Atoi(resp.Header.Get("Retry-After"))
		}
	case resp.StatusCode == http.StatusGatewayTimeout:
		e.Kind = KindTimeout
	case resp.StatusCode == http.StatusBadGateway:
		e.Kind = KindProvider
	case resp.StatusCode == http.StatusBadRequest, resp.StatusCode == http.StatusRequestEntityTooLarge:
		e.Kind = KindInvalid
	default:
		// 401/403 (JWT o clave interna no coinciden entre servicios), 404
		// (servicio de IA sin el endpoint), 5xx: indisponible.
		e.Kind = KindUnavailable
	}
	return nil, e
}

// Quota consulta la cuota del usuario del JWT reenviado. No consume cupo.
func (c *HTTPClient) Quota(ctx context.Context, authHeader string) (*Quota, error) {
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodGet, c.baseURL+"/ai/note-tutor/quota", nil)
	if err != nil {
		return nil, &Error{Kind: KindUnavailable, Code: "request"}
	}
	httpReq.Header.Set("Authorization", authHeader)
	httpReq.Header.Set("X-Internal-Key", c.internalKey)
	resp, err := c.http.Do(httpReq)
	if err != nil {
		var netErr interface{ Timeout() bool }
		if errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &netErr) && netErr.Timeout()) {
			return nil, &Error{Kind: KindTimeout, Code: "timeout"}
		}
		return nil, &Error{Kind: KindUnavailable, Code: "network"}
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if err != nil || resp.StatusCode != http.StatusOK {
		return nil, &Error{Kind: KindUnavailable, Code: "quota_unavailable", Status: resp.StatusCode}
	}
	var q Quota
	if err := json.Unmarshal(raw, &q); err != nil || q.Limit <= 0 || q.Remaining < 0 || q.Remaining > q.Limit {
		return nil, &Error{Kind: KindUnavailable, Code: "invalid_quota", Status: resp.StatusCode}
	}
	return &q, nil
}
