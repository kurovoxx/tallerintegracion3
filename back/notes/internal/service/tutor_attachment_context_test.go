package service

import (
	"strings"
	"testing"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

func ctxFixture() (pdf, img *model.Attachment, cands []*tutorAttachmentCandidate) {
	t0 := time.Now()
	pdf = testAtt("solicitud-beca.pdf", "application/pdf", t0)
	img = testAtt("grafico-experimentos.png", "image/png", t0.Add(time.Second))
	cands = buildTutorAttachmentCandidates([]*model.Attachment{pdf, img}, "")
	return
}

func answerUsing(content string, recs ...model.TutorAttachmentRecord) *model.TutorMessage {
	return &model.TutorMessage{Role: model.TutorRoleAssistant, Content: content, Attachments: recs}
}

func read(a *model.Attachment, label string) model.TutorAttachmentRecord {
	return model.TutorAttachmentRecord{ID: a.ID, Label: label, Name: *a.FileName, Status: AttachmentStatusRead}
}

func TestSeleccionContextual_Seguimiento(t *testing.T) {
	pdf, img, cands := ctxFixture()
	note := "Apunte sobre becas. La energía potencial se calcula como Ep = m·g·h."
	recentPDF := []*model.TutorMessage{
		{Role: model.TutorRoleUser, Content: "¿Qué dice el PDF?"},
		answerUsing("El PDF es una solicitud de beca de Melbrook presentada el 3 de marzo.", read(pdf, "PDF 1"),
			model.TutorAttachmentRecord{ID: img.ID, Label: "Imagen 1", Status: AttachmentStatusNotNeeded}),
	}
	names := func(sel tutorAttachmentSelection) string {
		var out []string
		for _, c := range sel.Selected {
			out = append(out, c.name)
		}
		return strings.Join(out, ",")
	}
	cases := []struct {
		q, want, reason string
		clarify         bool
	}{
		// B. Seguimiento: vuelve a enviar el PDF sin que lo nombren.
		{"¿Qué fecha aparece?", "solicitud-beca.pdf", selectionFollowUp, false},
		// «solicitud» coincide con el nombre y «página» indica PDF: se elige
		// por referencia explícita (mismo archivo).
		{"¿Y cuál era el estado de esa solicitud?", "solicitud-beca.pdf", "explicit|follow_up", false},
		{"¿En qué página aparece?", "solicitud-beca.pdf", "explicit|follow_up", false},
		{"¿Y Melbrook dónde queda?", "solicitud-beca.pdf", selectionFollowUp, false}, // término que solo salió del PDF
		// C. Se responde con lo ya dicho: sin archivos.
		{"Explícame qué significa esta fórmula que acabas de mencionar", "", "", false},
		{"Resume en una frase lo que dijiste", "", "", false},
		{"¿Por qué la energía potencial depende de la altura?", "", "", false},
		// A. Referencia explícita a otro archivo: manda la explícita.
		{"¿Qué muestra el gráfico?", "grafico-experimentos.png", selectionExplicit, false},
	}
	for _, c := range cases {
		sel, reason := selectTutorAttachmentsInContext(c.q, cands, tutorSelectionContext{NoteText: note, Recent: recentPDF})
		okReason := reason == c.reason || (strings.Contains(c.reason, "|") && strings.Contains(c.reason, reason) && reason != "")
		if names(sel) != c.want || !okReason || sel.Clarify != c.clarify {
			t.Errorf("%q: archivos=%q razón=%q aclarar=%v (esperaba %q, %q, %v)", c.q, names(sel), reason, sel.Clarify, c.want, c.reason, c.clarify)
		}
	}
	// Con una imagen leída antes, «¿cuánto vale T3?» vuelve a la imagen.
	recentImg := []*model.TutorMessage{answerUsing("En el gráfico, T2 vale 27.", read(img, "Imagen 1"))}
	if sel, r := selectTutorAttachmentsInContext("¿Y cuánto vale T3?", cands, tutorSelectionContext{NoteText: note, Recent: recentImg}); names(sel) != "grafico-experimentos.png" || r != selectionFollowUp {
		t.Errorf("seguimiento de imagen: %q %q", names(sel), r)
	}
	// Fuera de la ventana (más de 3 respuestas después) ya no está activo.
	old := append([]*model.TutorMessage{}, recentPDF...)
	for i := 0; i < followUpWindow; i++ {
		old = append(old, &model.TutorMessage{Role: model.TutorRoleUser, Content: "otra"}, answerUsing("respuesta de texto"))
	}
	if sel, _ := selectTutorAttachmentsInContext("¿Qué fecha aparece?", cands, tutorSelectionContext{NoteText: note, Recent: old}); len(sel.Selected) != 0 {
		t.Errorf("fuera de la ventana no debe reenviar: %q", names(sel))
	}
	// Nunca se envían todos: solo los leídos en la respuesta activa.
	if sel, _ := selectTutorAttachmentsInContext("¿Qué fecha aparece?", cands, tutorSelectionContext{NoteText: note, Recent: recentPDF}); len(sel.Selected) != 1 {
		t.Errorf("solo el archivo activo: %q", names(sel))
	}
}

func TestSeleccionContextual_DatoQueNoEstaEnElTexto(t *testing.T) {
	_, _, cands := ctxFixture()
	note := "Apunte sobre energía potencial gravitatoria: Ep = m·g·h."
	// D. Sin archivos activos y un dato que el texto no contiene: aclarar.
	sel, reason := selectTutorAttachmentsInContext("¿Cuál es el código de registro del laboratorio?", cands, tutorSelectionContext{NoteText: note})
	if !sel.Clarify || reason != selectionMaybeInFile || len(sel.Options) != 2 {
		t.Fatalf("dato fuera del texto: %+v %q", sel, reason)
	}
	// «¿Cuál es …?» de un dato ausente (plural/singular no engaña).
	sel, reason = selectTutorAttachmentsInContext("¿Cuál es la altura máxima usada en el experimento?", cands,
		tutorSelectionContext{NoteText: "Energía potencial: Ep = m·g·h, con h la altura. Incluye experimentos."})
	if !sel.Clarify || reason != selectionMaybeInFile {
		t.Fatalf("«cuál es» de un dato ausente: %+v %q", sel, reason)
	}
	// El dato está en el texto: sin archivos ni aclaración.
	sel, reason = selectTutorAttachmentsInContext("¿Cuál es la fórmula de la energía potencial gravitatoria?", cands, tutorSelectionContext{NoteText: note})
	if sel.Clarify || len(sel.Selected) != 0 || reason != "" {
		t.Fatalf("respondible con el texto: %+v %q", sel, reason)
	}
	// Pregunta general sin dato concreto: sin archivos.
	if sel, _ := selectTutorAttachmentsInContext("Dame un ejemplo de energía cinética", cands, tutorSelectionContext{NoteText: note}); sel.Clarify || len(sel.Selected) != 0 {
		t.Fatalf("explicación general: %+v", sel)
	}
}
