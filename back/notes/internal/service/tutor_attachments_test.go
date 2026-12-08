package service

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	notesv1 "github.com/kurovoxx/tallerintegracion3/back/notes/internal/gen/notesv1/v1"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

func testAtt(name, mime string, created time.Time) *model.Attachment {
	n := name
	return &model.Attachment{ID: uuid.NewString(), NoteID: "nota", FileName: &n, FileType: mime, CreatedAt: created}
}

func TestTutorCandidates_EtiquetasYOrden(t *testing.T) {
	t0 := time.Date(2026, 12, 1, 10, 0, 0, 0, time.UTC)
	pdf := testAtt("guia.pdf", "application/pdf", t0)
	late := testAtt("diagrama-final.png", "image/png", t0.Add(time.Hour))
	inline2 := testAtt("IMG_002.png", "image/png", t0.Add(2*time.Hour))
	inline1 := testAtt("captura.jpg", "image/jpeg", t0.Add(3*time.Hour))
	md := "Intro ![circuito en serie](attachment:" + inline1.ID + ")\nTexto ![](attachment:" + inline2.ID + ")"
	cands := buildTutorAttachmentCandidates([]*model.Attachment{pdf, late, inline2, inline1}, md)
	var got []string
	for _, c := range cands {
		got = append(got, c.label+"="+c.name)
	}
	want := "Imagen 1=captura.jpg Imagen 2=IMG_002.png PDF 1=guia.pdf Imagen 3=diagrama-final.png"
	if strings.Join(got, " ") != want {
		t.Fatalf("orden/etiquetas:\n got %s\nwant %s", strings.Join(got, " "), want)
	}
	out := replaceTutorAttachmentRefs(md+" [x](attachment:"+uuid.NewString()+")", cands)
	if strings.Contains(out, "attachment:") || !strings.Contains(out, "[Imagen 1 «captura.jpg»: circuito en serie]") || !strings.Contains(out, "[Imagen 2 «IMG_002.png»]") || !strings.Contains(out, "[adjunto no disponible]") {
		t.Fatalf("referencias: %s", out)
	}
}

func TestSelectTutorAttachments(t *testing.T) {
	t0 := time.Now()
	circuito := testAtt("circuito-rlc.png", "image/png", t0)
	grafico := testAtt("grafico-ventas.png", "image/png", t0.Add(time.Second))
	guia := testAtt("guia-ejercicios.pdf", "application/pdf", t0.Add(2*time.Second))
	cands := buildTutorAttachmentCandidates([]*model.Attachment{circuito, grafico, guia}, "")
	names := func(sel tutorAttachmentSelection) string {
		var out []string
		for _, c := range sel.Selected {
			out = append(out, c.name)
		}
		return strings.Join(out, ",")
	}
	cases := []struct {
		q       string
		want    string
		clarify bool
	}{
		{"¿Qué es una derivada?", "", false},
		{"Explícame la imagen del circuito", "circuito-rlc.png", false},
		{"¿Qué significa el gráfico de la página 3 del PDF?", "guia-ejercicios.pdf", false},
		{"Explícame el documento PDF", "guia-ejercicios.pdf", false},
		{"Compara las dos imágenes del apunte", "circuito-rlc.png,grafico-ventas.png", false},
		{"¿Qué fórmula aparece en la segunda imagen?", "grafico-ventas.png", false},
		{"Explícame la imagen 1", "circuito-rlc.png", false},
		{"¿Y la última imagen?", "grafico-ventas.png", false},
		{"Explícame la imagen", "", true},
		{"Explícame la quinta imagen", "", true},
		{"Resume todos los adjuntos", "circuito-rlc.png,grafico-ventas.png,guia-ejercicios.pdf", false},
		{"Compara las tres imágenes", "", true},
		{"¿Qué muestra el grafico de ventas?", "grafico-ventas.png", false},
	}
	for _, c := range cases {
		sel := selectTutorAttachments(c.q, cands)
		if names(sel) != c.want || sel.Clarify != c.clarify {
			t.Errorf("%q: seleccionados=%q aclarar=%v (esperaba %q, %v)", c.q, names(sel), sel.Clarify, c.want, c.clarify)
		}
	}
	if sel := selectTutorAttachments("¿Qué hay en la página 7 del PDF?", cands); sel.PageHint != 7 {
		t.Errorf("página: %d", sel.PageHint)
	}
	// Un gráfico pedido sin imágenes en el apunte se busca en el PDF.
	onlyPDF := buildTutorAttachmentCandidates([]*model.Attachment{guia}, "")
	if sel := selectTutorAttachments("Explícame el gráfico", onlyPDF); names(sel) != "guia-ejercicios.pdf" {
		t.Errorf("gráfico dentro del PDF: %q", names(sel))
	}
	if sel := selectTutorAttachments("Explícame la imagen", nil); len(sel.Selected) != 0 || sel.Clarify {
		t.Error("sin adjuntos no hay selección")
	}
}

func TestTutorAttachmentCache_TTLMemoriaYAislamiento(t *testing.T) {
	c := newTutorAttachmentCache(time.Minute, 10)
	now := time.Now()
	c.now = func() time.Time { return now }
	c.put("u1|a", []byte("12345"), "image/png")
	if _, _, ok := c.get("u2|a"); ok {
		t.Fatal("la clave incluye al usuario")
	}
	if d, _, ok := c.get("u1|a"); !ok || string(d) != "12345" {
		t.Fatal("acierto")
	}
	c.put("u1|b", []byte("123456"), "image/png") // supera 10 bytes: expulsa la menos reciente
	if _, _, ok := c.get("u1|a"); ok {
		t.Fatal("límite de memoria (LRU)")
	}
	c.put("u1|grande", make([]byte, 11), "x") // mayor que el máximo: no se guarda
	if _, _, ok := c.get("u1|grande"); ok {
		t.Fatal("no guarda archivos mayores que la caché")
	}
	now = now.Add(2 * time.Minute)
	if _, _, ok := c.get("u1|b"); ok {
		t.Fatal("caducidad")
	}
	var nilCache *tutorAttachmentCache
	nilCache.put("k", []byte("x"), "y")
	if _, _, ok := nilCache.get("k"); ok {
		t.Fatal("caché desactivada")
	}
}

// Eliminación de cuenta: el consentimiento se borra; si falla, PENDING.
func TestAccountDeletionCleanup_BorraConsentimientoDeAdjuntos(t *testing.T) {
	svc, _, _, _, _, _, _, _ := newTestService()
	consent := NewMemoryTutorConsentStore()
	svc.SetTutorConsentStore(consent)
	svc.SetAccountDeletionRepository(&accountDeletionStoreFake{})
	user, other := uuid.NewString(), uuid.NewString()
	ctx := context.Background()
	_, _ = consent.Grant(ctx, user, TutorAttachmentConsentVersion)
	_, _ = consent.Grant(ctx, other, TutorAttachmentConsentVersion)
	if st := svc.AccountDeletionCleanup(ctx, user); st != notesv1.AccountCleanupStatus_ACCOUNT_CLEANUP_STATUS_COMPLETE {
		t.Fatalf("status = %v", st)
	}
	if c, _ := consent.Get(ctx, user); c != nil {
		t.Fatal("el consentimiento de la cuenta eliminada debe borrarse")
	}
	if c, _ := consent.Get(ctx, other); !c.ActiveFor(TutorAttachmentConsentVersion) {
		t.Fatal("el de otros usuarios se conserva")
	}
	if _, err := consent.Grant(ctx, user, TutorAttachmentConsentVersion); err == nil {
		t.Fatal("una cuenta eliminada no puede volver a escribir")
	}
}

func TestTutorAttachmentConsent_ActiveFor(t *testing.T) {
	now := time.Now()
	var none *model.TutorAttachmentConsent
	cases := map[string]struct {
		c    *model.TutorAttachmentConsent
		want bool
	}{
		"sin fila":       {none, false},
		"vigente":        {&model.TutorAttachmentConsent{Version: TutorAttachmentConsentVersion}, true},
		"revocado":       {&model.TutorAttachmentConsent{Version: TutorAttachmentConsentVersion, RevokedAt: &now}, false},
		"aviso anterior": {&model.TutorAttachmentConsent{Version: "2020-01-01"}, false},
	}
	for name, c := range cases {
		if got := c.c.ActiveFor(TutorAttachmentConsentVersion); got != c.want {
			t.Errorf("%s: %v", name, got)
		}
	}
}
