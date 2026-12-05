package service

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
)

// HTTPSubjectNameAI llama a POST {AI_SERVICE_URL}/ai/generate de back/ai.
// Reenvía el JWT del propio usuario (back/ai lo exige) y no comparte datos
// académicos: solo el texto que el estudiante escribió como nombre de ramo.
type HTTPSubjectNameAI struct {
	baseURL string
	client  *http.Client
}

func NewHTTPSubjectNameAI(baseURL string, client *http.Client) *HTTPSubjectNameAI {
	if client == nil {
		client = &http.Client{}
	}
	return &HTTPSubjectNameAI{baseURL: strings.TrimRight(baseURL, "/"), client: client}
}

const subjectNamePrompt = `Eres un asistente que normaliza nombres de asignaturas universitarias en Chile.
Responde SOLO con el nombre canónico de la asignatura, en español, con tildes y mayúsculas iniciales,
y con número romano si es una secuencia (por ejemplo "Cálculo II"). Sin comillas ni explicación.
Si el texto no corresponde a una asignatura, responde con una línea vacía.
Texto del estudiante: `

func (a *HTTPSubjectNameAI) SuggestSubjectName(ctx context.Context, authHeader, query string) (string, error) {
	body, err := json.Marshal(map[string]string{
		"input":     subjectNamePrompt + query,
		"operation": "subject-name",
	})
	if err != nil {
		return "", err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, a.baseURL+"/ai/generate", bytes.NewReader(body))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	if authHeader != "" {
		req.Header.Set("Authorization", authHeader)
	}
	resp, err := a.client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if err != nil {
		return "", err
	}
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("back/ai respondió %d", resp.StatusCode)
	}
	var out struct {
		Output string `json:"output"`
	}
	if err := json.Unmarshal(raw, &out); err != nil {
		return "", fmt.Errorf("respuesta de back/ai inválida: %w", err)
	}
	return out.Output, nil
}
