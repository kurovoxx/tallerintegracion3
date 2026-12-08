package httpHandler

import (
	"bytes"
	"encoding/json"
	"image"
	"image/png"
	"net/http"
	"strings"
	"testing"

	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/ai/internal/service"
)

func pngBytes(t *testing.T, w, h int) []byte {
	t.Helper()
	var b bytes.Buffer
	if err := png.Encode(&b, image.NewRGBA(image.Rect(0, 0, w, h))); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

func withAttachment(t *testing.T, data []byte) model.NoteTutorRequest {
	req := validBody()
	req.Attachments = []model.NoteTutorAttachment{{Label: "Imagen 1", Name: "circuito.png", MimeType: service.TutorMimePNG, Data: data}}
	return req
}

func decodeTutor(t *testing.T, raw []byte) model.NoteTutorResponse {
	t.Helper()
	var r model.NoteTutorResponse
	if err := json.Unmarshal(raw, &r); err != nil {
		t.Fatal(err)
	}
	return r
}

// Pregunta con adjuntos: 2 unidades; sin adjuntos: 1.
func TestNoteTutor_CuotaAdicionalPorAdjuntos(t *testing.T) {
	ai := &fakeAI{}
	r, limiter, _ := tutorRouter(ai, 20)
	tok := token(t, "u-adj")
	w := ask(r, tok, testInternalKey, withAttachment(t, pngBytes(t, 50, 50)))
	resp := decodeTutor(t, w.Body.Bytes())
	if w.Code != http.StatusOK || resp.QuotaCost != 2 || resp.Remaining != 18 || resp.AttachmentsSent != 1 {
		t.Fatalf("con adjunto: %d %+v", w.Code, resp)
	}
	if len(ai.last.Attachments) != 1 || ai.last.Attachments[0].Label != "Imagen 1" {
		t.Fatalf("el servicio recibe el adjunto validado: %+v", ai.last.Attachments)
	}
	w = ask(r, tok, testInternalKey, validBody())
	if resp := decodeTutor(t, w.Body.Bytes()); resp.QuotaCost != 1 || resp.Remaining != 17 {
		t.Fatalf("sin adjunto: %+v", resp)
	}
	if limiter.Remaining("u-adj") != 17 {
		t.Fatal("cuota inconsistente")
	}
}

// Con 1 unidad: la pregunta con adjuntos se rechaza (429, required 2) sin
// llamar a Gemini; la de texto sí pasa.
func TestNoteTutor_AdjuntosSinCuotaSuficiente(t *testing.T) {
	ai := &fakeAI{}
	r, _, _ := tutorRouter(ai, 1)
	tok := token(t, "u-1")
	w := ask(r, tok, testInternalKey, withAttachment(t, pngBytes(t, 10, 10)))
	if w.Code != http.StatusTooManyRequests || !strings.Contains(w.Body.String(), `"required":2`) || !strings.Contains(w.Body.String(), `"remaining":1`) {
		t.Fatalf("429 con required: %d %s", w.Code, w.Body.String())
	}
	if ai.calls != 0 {
		t.Fatal("no debe llegar al proveedor")
	}
	if w := ask(r, tok, testInternalKey, validBody()); w.Code != http.StatusOK {
		t.Fatalf("la pregunta de texto sí cabe: %d", w.Code)
	}
}

// Si Gemini falla, no se cobra (se devuelven las unidades de esa petición).
func TestNoteTutor_FalloDeGeminiDevuelveCuota(t *testing.T) {
	for _, withAtt := range []bool{false, true} {
		ai := &fakeAI{err: service.ErrTutorOverloaded}
		r, limiter, _ := tutorRouter(ai, 20)
		tok := token(t, "u-f")
		body := validBody()
		if withAtt {
			body = withAttachment(t, pngBytes(t, 10, 10))
		}
		if w := ask(r, tok, testInternalKey, body); w.Code != http.StatusServiceUnavailable {
			t.Fatalf("503: %d", w.Code)
		}
		if limiter.Remaining("u-f") != 20 {
			t.Fatalf("adjunto=%v: un fallo no debe consumir cuota (%d)", withAtt, limiter.Remaining("u-f"))
		}
	}
}

// Un adjunto inválido (dañado o falso) se rechaza antes de la cuota y del
// proveedor.
func TestNoteTutor_AdjuntoInvalidoNoConsume(t *testing.T) {
	ai := &fakeAI{}
	r, limiter, _ := tutorRouter(ai, 20)
	tok := token(t, "u-inv")
	req := validBody()
	req.Attachments = []model.NoteTutorAttachment{{Label: "PDF 1", MimeType: service.TutorMimePDF, Data: []byte("no soy un pdf")}}
	w := ask(r, tok, testInternalKey, req)
	if w.Code != http.StatusBadRequest || errCode(t, w) != "invalid_attachment" || ai.calls != 0 || limiter.Remaining("u-inv") != 20 {
		t.Fatalf("%d %s calls=%d", w.Code, w.Body.String(), ai.calls)
	}
}

// El cuerpo admite adjuntos de varios MB (más que el antiguo 1 MiB) y sigue
// acotado.
func TestNoteTutor_CuerpoConAdjuntosGrandes(t *testing.T) {
	ai := &fakeAI{}
	r, _, _ := tutorRouter(ai, 20)
	big := pngBytes(t, 2000, 2000)                       // PNG válido (comprimido)
	big = append(big, bytes.Repeat([]byte{0}, 3<<20)...) // relleno tras IEND: sigue decodificando la cabecera
	if w := ask(r, token(t, "u-big"), testInternalKey, withAttachment(t, big)); w.Code != http.StatusOK {
		t.Fatalf("adjunto de ~3 MB: %d %s", w.Code, w.Body.String())
	}
	huge := withAttachment(t, bytes.Repeat([]byte{1}, 40<<20))
	if w := ask(r, token(t, "u-big"), testInternalKey, huge); w.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("cuerpo enorme: %d", w.Code)
	}
}
