package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"strings"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/model"
)

// Llamada multi-turno a Gemini para el tutor de apuntes (5_4_3).
//
// Diferencias deliberadas con Generate/ConvertPDFToMarkdown (que no se tocan):
//   - roles user/model + systemInstruction (conversación real);
//   - la API key viaja en la cabecera x-goog-api-key, nunca en la URL;
//   - NO usa el rateTracker interno del servicio (clave por prefijo de input
//     o nombre de archivo, compartida entre usuarios): la cuota del tutor se
//     aplica por user_id del JWT en el handler, con un limitador propio;
//   - timeout por intento acotado y como máximo UN reintento, solo cuando
//     Gemini rechaza la petición sin procesarla (429/503), para no duplicar
//     consumo; un timeout o un corte de red no se reintenta.

const geminiDefaultBaseURL = "https://generativelanguage.googleapis.com"

type geminiChatRequest struct {
	SystemInstruction *geminiContent          `json:"systemInstruction,omitempty"`
	Contents          []geminiRoleContent     `json:"contents"`
	GenerationConfig  geminiChatGenerationCfg `json:"generationConfig"`
}

type geminiRoleContent struct {
	Role  string       `json:"role"`
	Parts []geminiPart `json:"parts"`
}

type geminiChatGenerationCfg struct {
	Temperature     float64 `json:"temperature"`
	MaxOutputTokens int     `json:"maxOutputTokens"`
}

type geminiChatResponse struct {
	Candidates []struct {
		Content      geminiContent `json:"content"`
		FinishReason string        `json:"finishReason"`
	} `json:"candidates"`
	PromptFeedback *struct {
		BlockReason string `json:"blockReason"`
	} `json:"promptFeedback,omitempty"`
	Error *geminiError `json:"error,omitempty"`
}

// buildGeminiTutorRequest traduce la petición preparada al formato de Gemini.
func buildGeminiTutorRequest(p PreparedNoteTutor, maxOutputTokens int) geminiChatRequest {
	contents := make([]geminiRoleContent, 0, len(p.History)+1)
	for _, t := range p.History {
		role := "user"
		if t.Role == model.TutorRoleAssistant {
			role = "model"
		}
		contents = append(contents, geminiRoleContent{Role: role, Parts: []geminiPart{{Text: t.Content}}})
	}
	contents = append(contents, geminiRoleContent{Role: "user", Parts: []geminiPart{{Text: p.Question}}})
	return geminiChatRequest{
		SystemInstruction: &geminiContent{Parts: []geminiPart{{Text: BuildTutorSystemInstruction(p)}}},
		Contents:          contents,
		GenerationConfig:  geminiChatGenerationCfg{Temperature: 0.3, MaxOutputTokens: maxOutputTokens},
	}
}

// NoteTutor implementa AIService.NoteTutor con Gemini.
func (s *GeminiAIService) NoteTutor(ctx context.Context, p PreparedNoteTutor) (model.NoteTutorResponse, error) {
	if s.cfg.GeminiAPIKey == "" {
		return model.NoteTutorResponse{}, fmt.Errorf("%w: sin clave configurada", ErrTutorUnavailable)
	}
	maxTokens := s.cfg.NoteTutorMaxOutputTokens
	if maxTokens <= 0 {
		maxTokens = 2048
	}
	timeout := s.cfg.NoteTutorTimeout
	if timeout <= 0 {
		timeout = 20 * time.Second
	}
	body, err := json.Marshal(buildGeminiTutorRequest(p, maxTokens))
	if err != nil {
		return model.NoteTutorResponse{}, fmt.Errorf("%w: serializar petición", ErrTutorProvider)
	}
	base := s.baseURL
	if base == "" {
		base = geminiDefaultBaseURL
	}
	url := strings.TrimRight(base, "/") + "/v1beta/models/" + s.cfg.GeminiModel + ":generateContent"

	var lastErr error
	for attempt := 0; attempt < 2; attempt++ {
		if attempt > 0 {
			select {
			case <-ctx.Done():
				return model.NoteTutorResponse{}, ErrTutorTimeout
			case <-time.After(time.Second):
			}
		}
		answer, finish, retry, err := s.tutorAttempt(ctx, url, body, timeout)
		if err == nil {
			return model.NoteTutorResponse{
				Answer:            answer,
				Provider:          "gemini",
				ContextTruncated:  p.ContextTruncated,
				ContextChars:      p.ContextChars,
				ContextTotalChars: p.ContextTotalChars,
				HistoryTurnsUsed:  p.HistoryTurns(),
				AnswerTruncated:   finish == "MAX_TOKENS",
			}, nil
		}
		lastErr = err
		if !retry {
			break
		}
	}
	return model.NoteTutorResponse{}, lastErr
}

// tutorAttempt hace un intento. retry=true solo si Gemini rechazó la
// petición sin procesarla (429/503).
func (s *GeminiAIService) tutorAttempt(parent context.Context, url string, body []byte, timeout time.Duration) (answer, finish string, retry bool, err error) {
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		return "", "", false, fmt.Errorf("%w: crear petición", ErrTutorProvider)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("x-goog-api-key", s.cfg.GeminiAPIKey)

	resp, err := s.httpClient.Do(req)
	if err != nil {
		if errors.Is(ctx.Err(), context.DeadlineExceeded) || errors.Is(err, context.DeadlineExceeded) {
			return "", "", false, ErrTutorTimeout
		}
		log.Printf("tutor: error de red con Gemini (%T)", err)
		return "", "", false, fmt.Errorf("%w: red", ErrTutorUnavailable)
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		if errors.Is(ctx.Err(), context.DeadlineExceeded) {
			return "", "", false, ErrTutorTimeout
		}
		return "", "", false, fmt.Errorf("%w: leer respuesta", ErrTutorUnavailable)
	}

	switch {
	case resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode == http.StatusServiceUnavailable:
		log.Printf("tutor: %s", s.redact(sanitizeGeminiError(resp.StatusCode, raw)))
		return "", "", true, fmt.Errorf("%w: Gemini %d", ErrTutorUnavailable, resp.StatusCode)
	case resp.StatusCode >= 500:
		log.Printf("tutor: %s", s.redact(sanitizeGeminiError(resp.StatusCode, raw)))
		return "", "", false, fmt.Errorf("%w: Gemini %d", ErrTutorUnavailable, resp.StatusCode)
	case resp.StatusCode != http.StatusOK:
		log.Printf("tutor: %s", s.redact(sanitizeGeminiError(resp.StatusCode, raw)))
		return "", "", false, fmt.Errorf("%w: Gemini %d", ErrTutorProvider, resp.StatusCode)
	}

	var gr geminiChatResponse
	if err := json.Unmarshal(raw, &gr); err != nil {
		return "", "", false, fmt.Errorf("%w: respuesta no JSON", ErrTutorProvider)
	}
	if gr.Error != nil {
		log.Printf("tutor: Gemini error %d", gr.Error.Code)
		return "", "", false, fmt.Errorf("%w: error en respuesta", ErrTutorProvider)
	}
	if gr.PromptFeedback != nil && gr.PromptFeedback.BlockReason != "" {
		log.Printf("tutor: Gemini bloqueó la petición (%s)", gr.PromptFeedback.BlockReason)
		return "", "", false, fmt.Errorf("%w: bloqueada (%s)", ErrTutorProvider, gr.PromptFeedback.BlockReason)
	}
	if len(gr.Candidates) == 0 {
		return "", "", false, fmt.Errorf("%w: sin candidatos", ErrTutorProvider)
	}
	var b strings.Builder
	for _, part := range gr.Candidates[0].Content.Parts {
		b.WriteString(part.Text)
	}
	text := strings.TrimSpace(b.String())
	if text == "" {
		log.Printf("tutor: Gemini sin texto (finishReason=%s)", gr.Candidates[0].FinishReason)
		return "", "", false, fmt.Errorf("%w: sin texto", ErrTutorProvider)
	}
	return text, gr.Candidates[0].FinishReason, false, nil
}

// redact elimina la API key de un texto destinado al log (defensa por si el
// proveedor la repitiera en un mensaje de error).
func (s *GeminiAIService) redact(msg string) string {
	if s.cfg.GeminiAPIKey == "" {
		return msg
	}
	return strings.ReplaceAll(msg, s.cfg.GeminiAPIKey, "[REDACTADA]")
}
