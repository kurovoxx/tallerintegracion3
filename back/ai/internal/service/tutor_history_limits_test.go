package service

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"testing"

	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/config"
	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/model"
)

// El historial indica qué archivos usaron respuestas anteriores, sin
// reenviarlos, y el modelo recibe la regla de que ya no los ve.
func TestBuildGeminiTutorRequest_HistorialConArchivosAnteriores(t *testing.T) {
	p, err := PrepareNoteTutor(model.NoteTutorRequest{
		NoteContent: "apunte", Question: "¿y la resistencia total?",
		History: []model.NoteTutorTurn{
			{Role: "user", Content: "explícame la imagen del circuito", UsedAttachments: []string{"no debe aparecer"}},
			{Role: "assistant", Content: "En la Imagen 1 hay tres resistencias.", UsedAttachments: []string{"Imagen 1 «circuito.png»"}},
		},
	}, DefaultNoteTutorLimits())
	if err != nil {
		t.Fatal(err)
	}
	if p.History[0].UsedAttachments != nil {
		t.Fatal("solo las respuestas llevan archivos usados")
	}
	req := buildGeminiTutorRequest(p, 1024, "low")
	sys := req.SystemInstruction.Parts[0].Text
	if !strings.Contains(sys, "A5.") || !strings.Contains(sys, "NO están disponibles ahora") ||
		!strings.Contains(sys, "necesito volver a revisar el PDF") || !strings.Contains(sys, "nunca lo menciones") {
		t.Fatal("falta la regla A5 en la instrucción de sistema")
	}
	model := req.Contents[1]
	if model.Role != "model" || len(model.Parts) != 2 {
		t.Fatalf("respuesta previa: %+v", model)
	}
	note := model.Parts[0].Text
	// Las etiquetas se limpian (sin «» ni marcas) antes de llegar al prompt.
	if !strings.Contains(note, "Imagen 1 circuito.png") || !strings.Contains(note, "ya NO está disponible en el turno actual") {
		t.Fatalf("nota: %q", note)
	}
	raw, _ := json.Marshal(req)
	if strings.Contains(string(raw), "inline_data") {
		t.Fatal("los archivos de turnos anteriores no se reenvían")
	}
	if strings.Contains(string(raw), "no debe aparecer") {
		t.Fatal("una pregunta del usuario no aporta archivos usados")
	}
}

func TestLimitesPorDefecto(t *testing.T) {
	l := DefaultNoteTutorLimits()
	if l.MaxAttachments != 10 || l.MaxAttachmentBytes != 10<<20 || l.MaxTotalAttachmentBytes != 10<<20 ||
		l.MaxPDFPages != 100 || l.MaxMediaTokens != 80000 || l.MaxGeminiRequestBytes != 20<<20 {
		t.Fatalf("límites: %+v", l)
	}
	if TutorTokensPerPDFPage != 560 || TutorTokensPerImage != 1120 {
		t.Fatal("estimación de tokens")
	}
	// El cuerpo máximo que acepta AI (base64 + margen) cabe en el máximo de
	// la petición a Gemini.
	if l.MaxRequestBytes() > int64(l.MaxGeminiRequestBytes) {
		t.Fatalf("cuerpo %d > petición Gemini %d", l.MaxRequestBytes(), l.MaxGeminiRequestBytes)
	}
	cfg := config.Load()
	if cfg.NoteTutorMaxTotalAttachmentBytes != 10<<20 || cfg.NoteTutorMaxGeminiRequestBytes != 20<<20 || cfg.NoteTutorMaxMediaTokens != 80000 {
		t.Fatalf("config por defecto: total=%d gemini=%d tokens=%d", cfg.NoteTutorMaxTotalAttachmentBytes, cfg.NoteTutorMaxGeminiRequestBytes, cfg.NoteTutorMaxMediaTokens)
	}
}

// Tamaño de la petición serializada: se rechaza antes de cobrar (estimación)
// y, como defensa, al serializar (medida exacta), sin llamar a Gemini.
func TestTamanoDePeticion(t *testing.T) {
	png := tutorTestImage(t, "png", 400, 400)
	lim := DefaultNoteTutorLimits()
	lim.MaxGeminiRequestBytes = 70 << 10 // 64 KiB de margen + algo
	big := strings.Repeat("x", 10<<10)
	_, err := PrepareNoteTutor(model.NoteTutorRequest{NoteContent: big, Question: "q",
		Attachments: []model.NoteTutorAttachment{{Label: "Imagen 1", MimeType: TutorMimePNG, Data: png}}}, lim)
	var in *TutorInputError
	if !errors.As(err, &in) || in.Code != "attachments_too_large" {
		t.Fatalf("estimación: %v", err)
	}
	// Defensa al serializar.
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		_, _ = w.Write([]byte(okAnswer("ok", "STOP")))
	})
	s.cfg = &config.Config{GeminiAPIKey: fakeKey, GeminiModel: "m", NoteTutorMaxOutputTokens: 100,
		NoteTutorTimeout: s.cfg.NoteTutorTimeout, NoteTutorTotalTimeout: s.cfg.NoteTutorTotalTimeout, NoteTutorMaxGeminiRequestBytes: 1024}
	p, err := PrepareNoteTutor(model.NoteTutorRequest{NoteContent: big, Question: "q"}, DefaultNoteTutorLimits())
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.NoteTutor(context.Background(), p); !errors.Is(err, ErrTutorRequestTooLarge) {
		t.Fatalf("serializado: %v", err)
	}
	if *calls != 0 {
		t.Fatal("no debe enviarse a Gemini")
	}
}
