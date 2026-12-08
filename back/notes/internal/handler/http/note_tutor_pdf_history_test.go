package http

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/service"
)

// --- Estados de adjuntos en el historial ---

type convView struct {
	Messages []model.TutorMessage `json:"messages"`
}

func TestTutorHistorial_EstadosDeAdjuntosPersisten(t *testing.T) {
	e := setupTutor(t, tutorOpts{})
	owner := uuid.NewString()
	id := e.note(t, owner, "private", "Apunte.")
	e.attach(t, owner, id, "circuito.png", "image/png", imgBytes(t, "png", 10, 10), 0)
	e.attach(t, owner, id, "danado.pdf", "application/pdf", []byte("%PDF-1.4 cortado"), 0)
	e.attach(t, owner, id, "otra.png", "image/png", imgBytes(t, "png", 10, 10), 0)
	grantConsent(t, e, owner)
	key := uuid.NewString()
	first := decodeAnswer(t, askWith(e, owner, id, map[string]any{"question": "Compara circuito y danado"}))
	_ = first
	// Con clave de idempotencia para probar el reintento.
	r := httptest.NewRequest(http.MethodPost, "/notes/"+id+"/ai/ask", strings.NewReader(`{"question":"Compara circuito con el danado","conversation_id":"`+first.Conversation.ID+`"}`))
	r.Header.Set("Authorization", "Bearer "+genToken(owner, "student"))
	r.Header.Set("X-Idempotency-Key", key)
	rec := httptest.NewRecorder()
	e.r.ServeHTTP(rec, r)
	a := decodeAnswer(t, rec)
	st := statusesOf(a)
	if st["circuito.png"] != service.AttachmentStatusRead || st["danado.pdf"] != service.AttachmentStatusUnreadable || a.AttachmentsNotUsed != 1 {
		t.Fatalf("respuesta original: %+v not_used=%d", a.Attachments, a.AttachmentsNotUsed)
	}

	// Reabrir la conversación: los estados vuelven tal cual (solo metadatos).
	w := req(e, http.MethodGet, owner, "/notes/"+id+"/ai/conversations/"+first.Conversation.ID, "")
	if strings.Contains(w.Body.String(), `"data"`) || strings.Contains(w.Body.String(), "iVBOR") {
		t.Fatal("el historial nunca guarda ni devuelve contenido de archivos")
	}
	var v convView
	_ = json.Unmarshal(w.Body.Bytes(), &v)
	last := v.Messages[len(v.Messages)-1]
	if last.Role != "assistant" || len(last.Attachments) != 3 {
		t.Fatalf("estados guardados: %+v", last.Attachments)
	}
	got := map[string]string{}
	for _, r := range last.Attachments {
		got[r.Name] = r.Status
		if r.Label == "" || r.MimeType == "" || r.ID == "" {
			t.Errorf("metadatos incompletos: %+v", r)
		}
	}
	if got["circuito.png"] != "read" || got["danado.pdf"] != "unreadable" || got["otra.png"] != "not_needed" {
		t.Fatalf("estados: %+v", got)
	}
	if v.Messages[len(v.Messages)-2].Attachments != nil {
		t.Fatal("la pregunta del usuario no lleva estados")
	}

	// Reintento con la misma clave: mismos estados, sin llamar a la IA.
	calls := e.ai.count()
	r = httptest.NewRequest(http.MethodPost, "/notes/"+id+"/ai/ask", strings.NewReader(`{"question":"Compara circuito con el danado","conversation_id":"`+first.Conversation.ID+`"}`))
	r.Header.Set("Authorization", "Bearer "+genToken(owner, "student"))
	r.Header.Set("X-Idempotency-Key", key)
	rec = httptest.NewRecorder()
	e.r.ServeHTTP(rec, r)
	rep := decodeAnswer(t, rec)
	if !rep.Replayed || e.ai.count() != calls || rep.QuotaCost != 2 || rep.AttachmentsNotUsed != 1 || statusesOf(rep)["danado.pdf"] != "unreadable" {
		t.Fatalf("reintento: %+v", rep)
	}

	// Pregunta siguiente SOLO de texto: el historial dice qué archivos se
	// leyeron antes, pero no los reenvía.
	decodeAnswer(t, ask(e, owner, id, "¿Y qué es la ley de Ohm?", first.Conversation.ID))
	sent := e.ai.last()
	if len(sent.Attachments) != 0 {
		t.Fatal("los archivos de turnos anteriores no se reenvían")
	}
	var used []string
	for _, turn := range sent.History {
		used = append(used, turn.UsedAttachments...)
		if turn.Role == "user" && len(turn.UsedAttachments) > 0 {
			t.Fatal("solo las respuestas llevan archivos usados")
		}
	}
	if len(used) == 0 || !strings.Contains(strings.Join(used, ","), "circuito.png") || strings.Contains(strings.Join(used, ","), "danado.pdf") {
		t.Fatalf("el historial indica solo los archivos leídos: %v", used)
	}
}
