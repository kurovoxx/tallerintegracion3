package service

import (
	"context"
	"errors"
	"fmt"
	"log"
	"math"
	"strings"
	"unicode/utf8"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/aitutor"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

// Tutor de IA sobre un apunte (5_4_3).
//
// Notes es el responsable de los permisos: la lectura pasa por NoteService.Get
// (mismo hasReadAccess y mismo 404 zero-knowledge que GET /notes/:id) y el
// contenido es SIEMPRE el guardado en Drive; el cliente solo envía la
// pregunta y el historial temporal. Si Get falla, no se llama a la IA.
// Sin persistencia: nada de la conversación se guarda.

// NoteTutorLimits acota la petición antes de enviarla al servicio de IA.
type NoteTutorLimits struct {
	MaxContextChars      int
	MaxQuestionChars     int
	MaxHistoryTurns      int // intercambios pregunta + respuesta
	MaxUserMsgChars      int
	MaxAssistantMsgChars int
}

// DefaultNoteTutorLimits son los valores aprobados para 5_4_3.
func DefaultNoteTutorLimits() NoteTutorLimits {
	return NoteTutorLimits{
		MaxContextChars:      40000,
		MaxQuestionChars:     2000,
		MaxHistoryTurns:      10,
		MaxUserMsgChars:      2000,
		MaxAssistantMsgChars: 8000,
	}
}

// TutorError es un error propio del tutor, con su estado HTTP.
type TutorError struct {
	Status            int
	Code              string
	Message           string
	RetryAfterSeconds int
}

func (e *TutorError) Error() string { return e.Code + ": " + e.Message }

// NoteTutorAnswer es la respuesta de POST /notes/:id/ai/ask.
type NoteTutorAnswer struct {
	NoteID            string `json:"note_id"`
	Answer            string `json:"answer"`
	Provider          string `json:"provider"`
	ContextTruncated  bool   `json:"context_truncated"`
	ContextChars      int    `json:"context_chars"`
	ContextTotalChars int    `json:"context_total_chars"`
	HistoryTurnsUsed  int    `json:"history_turns_used"`
	AnswerTruncated   bool   `json:"answer_truncated"`
	Remaining         int    `json:"remaining"`
}

// NoteTutorService orquesta permisos + contenido de Drive + servicio de IA.
type NoteTutorService struct {
	notes  *NoteService
	ai     aitutor.Client
	limits NoteTutorLimits
}

// NewNoteTutorService: ai nil = tutor no configurado (503 ai_unavailable).
func NewNoteTutorService(notes *NoteService, ai aitutor.Client, limits NoteTutorLimits) *NoteTutorService {
	return &NoteTutorService{notes: notes, ai: ai, limits: limits}
}

// Ask responde una pregunta sobre el apunte noteID para requesterID.
// authHeader es el "Authorization: Bearer …" ya validado por el middleware;
// se reenvía para que el servicio de IA cuente la cuota de ESE usuario.
func (s *NoteTutorService) Ask(ctx context.Context, requesterID, authHeader, noteID, question string, history []aitutor.Turn) (*NoteTutorAnswer, error) {
	if s == nil || s.ai == nil {
		return nil, &TutorError{Status: 503, Code: utils.ErrAIUnavailable, Message: "El tutor de IA no está disponible en este momento"}
	}
	question = strings.TrimSpace(question)
	if question == "" {
		return nil, &TutorError{Status: 400, Code: utils.ErrQuestionRequired, Message: "Escribe una pregunta"}
	}
	if utf8.RuneCountInString(question) > s.limits.MaxQuestionChars {
		return nil, &TutorError{Status: 400, Code: utils.ErrQuestionTooLong, Message: fmt.Sprintf("La pregunta supera los %d caracteres", s.limits.MaxQuestionChars)}
	}
	hist, err := s.normalizeHistory(history)
	if err != nil {
		return nil, err
	}

	// Permisos + contenido real (Drive). Cualquier error (404 zero-knowledge,
	// 410, nota no disponible, Drive caído) se devuelve tal cual y la IA no
	// recibe ninguna llamada.
	note, err := s.notes.Get(ctx, requesterID, noteID)
	if err != nil {
		return nil, err
	}
	content := ""
	if note.Content != nil {
		content = *note.Content
	}
	if strings.TrimSpace(content) == "" {
		return nil, &TutorError{Status: 422, Code: utils.ErrNoteEmpty, Message: "El apunte no tiene contenido para consultar"}
	}
	total := utf8.RuneCountInString(content)
	sent, truncated := TruncateNoteContent(content, s.limits.MaxContextChars)

	resp, err := s.ai.Ask(ctx, authHeader, aitutor.Request{
		NoteID:            note.ID,
		NoteTitle:         note.Title,
		NoteContent:       sent,
		ContentTruncated:  truncated,
		ContentTotalChars: total,
		History:           hist,
		Question:          question,
	})
	if err != nil {
		return nil, translateTutorError(note.ID, err)
	}
	return &NoteTutorAnswer{
		NoteID:            note.ID,
		Answer:            resp.Answer,
		Provider:          resp.Provider,
		ContextTruncated:  resp.ContextTruncated || truncated,
		ContextChars:      resp.ContextChars,
		ContextTotalChars: total,
		HistoryTurnsUsed:  resp.HistoryTurnsUsed,
		AnswerTruncated:   resp.AnswerTruncated,
		Remaining:         resp.Remaining,
	}, nil
}

func translateTutorError(noteID string, err error) error {
	var ae *aitutor.Error
	if !errors.As(err, &ae) {
		log.Printf("notes: tutor IA note=%s error inesperado: %v", noteID, err)
		return &TutorError{Status: 503, Code: utils.ErrAIUnavailable, Message: "El tutor de IA no está disponible en este momento"}
	}
	log.Printf("notes: tutor IA note=%s %v", noteID, ae)
	switch ae.Kind {
	case aitutor.KindRateLimited:
		msg := "Alcanzaste el límite de preguntas por hora al tutor de IA"
		if ae.RetryAfterSeconds > 0 {
			msg += fmt.Sprintf(". Podrás volver a preguntar en %d min", int(math.Ceil(float64(ae.RetryAfterSeconds)/60)))
		}
		return &TutorError{Status: 429, Code: utils.ErrRateLimited, Message: msg, RetryAfterSeconds: ae.RetryAfterSeconds}
	case aitutor.KindTimeout:
		return &TutorError{Status: 504, Code: utils.ErrAITimeout, Message: "El tutor de IA tardó demasiado en responder"}
	case aitutor.KindProvider:
		return &TutorError{Status: 502, Code: utils.ErrAIProvider, Message: "El tutor de IA no pudo generar una respuesta"}
	case aitutor.KindInvalid:
		if ae.Code == utils.ErrQuestionRequired || ae.Code == utils.ErrQuestionTooLong {
			return &TutorError{Status: 400, Code: ae.Code, Message: ae.Message}
		}
		return &TutorError{Status: 502, Code: utils.ErrAIProvider, Message: "El tutor de IA no pudo generar una respuesta"}
	default:
		return &TutorError{Status: 503, Code: utils.ErrAIUnavailable, Message: "El tutor de IA no está disponible en este momento"}
	}
}

// normalizeHistory valida roles y acota el historial: últimos MaxHistoryTurns
// intercambios, mensajes vacíos fuera, cada mensaje con su tope.
func (s *NoteTutorService) normalizeHistory(in []aitutor.Turn) ([]aitutor.Turn, error) {
	if max := s.limits.MaxHistoryTurns * 2 * 4; len(in) > max {
		in = in[len(in)-max:]
	}
	out := make([]aitutor.Turn, 0, len(in))
	for _, t := range in {
		role := strings.ToLower(strings.TrimSpace(t.Role))
		if role != "user" && role != "assistant" {
			return nil, &TutorError{Status: 400, Code: utils.ErrInvalidHistory, Message: "El historial de la conversación no es válido"}
		}
		text := strings.TrimSpace(t.Content)
		if text == "" {
			continue
		}
		limit := s.limits.MaxUserMsgChars
		if role == "assistant" {
			limit = s.limits.MaxAssistantMsgChars
		}
		if cut, truncated := truncateRunes(text, limit); truncated {
			text = cut + "…"
		}
		out = append(out, aitutor.Turn{Role: role, Content: text})
	}
	if max := s.limits.MaxHistoryTurns * 2; len(out) > max {
		out = out[len(out)-max:]
	}
	return out, nil
}

// TruncateNoteContent recorta el apunte a max caracteres sin partir runas,
// preferentemente en un salto de línea, cerrando un bloque de código o de
// LaTeX que hubiera quedado abierto. Copia idéntica de
// back/ai/internal/service/note_tutor.go (los módulos Go no se importan entre
// sí): mantener ambas iguales.
func TruncateNoteContent(content string, max int) (string, bool) {
	cut, truncated := truncateRunes(content, max)
	if !truncated {
		return content, false
	}
	// Cortar en el último salto de línea si cae en el último 10 %.
	if idx := strings.LastIndex(cut, "\n"); idx > 0 && idx >= len(cut)*9/10 {
		cut = cut[:idx]
	}
	if strings.Count(cut, "```")%2 == 1 {
		cut += "\n```"
	}
	if strings.Count(cut, "$$")%2 == 1 {
		cut += "$$"
	}
	return cut, true
}

// truncateRunes corta s a max runas (no bytes).
func truncateRunes(s string, max int) (string, bool) {
	if max <= 0 || utf8.RuneCountInString(s) <= max {
		return s, false
	}
	i := 0
	for pos := range s {
		if i == max {
			return s[:pos], true
		}
		i++
	}
	return s, false
}
