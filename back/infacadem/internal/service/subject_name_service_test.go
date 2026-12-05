package service

import (
	"context"
	"errors"
	"testing"
	"time"
)

type fakeNameSource struct {
	catalog      []string
	frequent     []string
	catalogErr   error
	frequentErr  error
	catalogCalls int
	lastMinUsers int
}

func (f *fakeNameSource) ListCatalogNames(context.Context) ([]string, error) {
	f.catalogCalls++
	return f.catalog, f.catalogErr
}

func (f *fakeNameSource) ListFrequentSubjectNames(_ context.Context, minUsers, _ int) ([]string, error) {
	f.lastMinUsers = minUsers
	return f.frequent, f.frequentErr
}

type fakeNameAI struct {
	answer string
	err    error
	calls  int
	auth   string
}

func (f *fakeNameAI) SuggestSubjectName(_ context.Context, authHeader, _ string) (string, error) {
	f.calls++
	f.auth = authHeader
	return f.answer, f.err
}

var testCatalog = []string{
	"Cálculo I", "Cálculo II", "Cálculo III", "Álgebra Lineal",
	"Programación Orientada a Objetos", "Estructuras de Datos",
	"Bases de Datos", "Física Mecánica", "Introducción a la Programación",
}

func newNameSvc(ai SubjectNameAI) (*SubjectNameService, *fakeNameSource) {
	src := &fakeNameSource{catalog: testCatalog, frequent: []string{"Taller de Integración", "calculo ii"}}
	return NewSubjectNameService(src, ai), src
}

func TestNormalizeSubjectName(t *testing.T) {
	cases := map[string]string{
		"Cálculo II":            "calculo 2",
		"  ÁLGEBRA   lineal! ":  "algebra lineal",
		"calculo2":              "calculo 2",
		"Física-Mecánica":       "fisica mecanica",
		"Inglés IV":             "ingles 4",
		"Programación (Sec. 1)": "programacion sec 1",
	}
	for in, want := range cases {
		if got := NormalizeSubjectName(in); got != want {
			t.Errorf("NormalizeSubjectName(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestSuggestRecommendsCanonicalName(t *testing.T) {
	svc, _ := newNameSvc(nil)
	cases := map[string]string{
		"calculo 2":           "Cálculo II",
		"CALC II":             "Cálculo II",
		"calculo2":            "Cálculo II",
		"algebra lin":         "Álgebra Lineal",
		"poo":                 "Programación Orientada a Objetos",
		"bd":                  "Bases de Datos",
		"intro a la prog":     "Introducción a la Programación",
		"fisica mecanic":      "Física Mecánica",
		"estructras de datos": "Estructuras de Datos", // typo
	}
	for q, want := range cases {
		out, err := svc.Suggest(context.Background(), q, false, "")
		if err != nil {
			t.Fatal(err)
		}
		if out.Recommended == nil || out.Recommended.Name != want {
			t.Errorf("Suggest(%q) recommended = %+v, want %q (similar %+v)", q, out.Recommended, want, out.Similar)
		}
	}
}

func TestSuggestExactMatchAndNumberedSequence(t *testing.T) {
	svc, _ := newNameSvc(nil)
	out, err := svc.Suggest(context.Background(), "Cálculo I", false, "")
	if err != nil {
		t.Fatal(err)
	}
	if out.Recommended == nil || out.Recommended.Score != 1 || out.Recommended.Source != SourceCatalog {
		t.Fatalf("recommended = %+v", out.Recommended)
	}
	for _, s := range out.Similar {
		if s.Name == "Cálculo II" {
			t.Fatal("otro número es otro ramo, no un similar de Cálculo I")
		}
	}

	// Sin número, la secuencia completa aparece para elegir.
	out, _ = svc.Suggest(context.Background(), "calculo", false, "")
	names := []string{}
	if out.Recommended != nil {
		names = append(names, out.Recommended.Name)
	}
	for _, s := range out.Similar {
		names = append(names, s.Name)
	}
	for _, want := range []string{"Cálculo I", "Cálculo II", "Cálculo III"} {
		found := false
		for _, n := range names {
			found = found || n == want
		}
		if !found {
			t.Errorf("falta %q en %v", want, names)
		}
	}
}

func TestSuggestNumberMismatchIsNotRecommended(t *testing.T) {
	svc, _ := newNameSvc(nil)
	out, _ := svc.Suggest(context.Background(), "calculo 5", false, "")
	if out.Recommended != nil {
		t.Fatalf("no debe recomendar otro número: %+v", out.Recommended)
	}
}

func TestSuggestDeduplicatesFrequentAgainstCatalog(t *testing.T) {
	svc, src := newNameSvc(nil)
	out, _ := svc.Suggest(context.Background(), "calculo ii", false, "")
	if out.Recommended.Source != SourceCatalog {
		t.Fatalf("el catálogo gana sobre el frecuente duplicado: %+v", out.Recommended)
	}
	for _, s := range out.Similar {
		if s.Name == "calculo ii" {
			t.Fatal("el nombre frecuente duplicado no debe repetirse")
		}
	}
	if src.lastMinUsers != frequentMinUsers {
		t.Fatalf("minUsers = %d", src.lastMinUsers)
	}
	out, _ = svc.Suggest(context.Background(), "taller integracion", false, "")
	if out.Recommended == nil || out.Recommended.Source != SourceFrequent {
		t.Fatalf("frecuente esperado: %+v", out.Recommended)
	}
}

func TestSuggestShortQueryReturnsEmpty(t *testing.T) {
	svc, src := newNameSvc(nil)
	out, err := svc.Suggest(context.Background(), " c ", false, "")
	if err != nil || out.Recommended != nil || len(out.Similar) != 0 {
		t.Fatalf("out=%+v err=%v", out, err)
	}
	if src.catalogCalls != 0 {
		t.Fatal("no debe consultar la BD para consultas cortas")
	}
}

func TestSuggestAIOnlyAsLastResort(t *testing.T) {
	ai := &fakeNameAI{answer: "\"Termodinámica Aplicada\".\nExplicación extra"}
	svc, _ := newNameSvc(ai)

	// Con coincidencia local confiable: no se ofrece ni se llama a la IA.
	out, _ := svc.Suggest(context.Background(), "calculo 2", true, "Bearer t")
	if out.AIAvailable || out.AIUsed || ai.calls != 0 {
		t.Fatalf("IA no debe usarse con match local: %+v calls=%d", out, ai.calls)
	}

	// Sin match local pero sin pedirla: solo se ofrece.
	out, _ = svc.Suggest(context.Background(), "termo aplicada", false, "Bearer t")
	if !out.AIAvailable || out.AIUsed || ai.calls != 0 {
		t.Fatalf("debe ofrecerse sin llamar: %+v calls=%d", out, ai.calls)
	}

	// Pedida explícitamente: se llama, se limpia la respuesta y se cachea.
	out, _ = svc.Suggest(context.Background(), "termo aplicada", true, "Bearer t")
	if !out.AIUsed || out.Recommended == nil || out.Recommended.Name != "Termodinámica Aplicada" || out.Recommended.Source != SourceAI {
		t.Fatalf("recomendación IA esperada: %+v", out.Recommended)
	}
	if ai.auth != "Bearer t" {
		t.Fatalf("debe reenviar el JWT del usuario, got %q", ai.auth)
	}
	_, _ = svc.Suggest(context.Background(), "termo aplicada", true, "Bearer t")
	if ai.calls != 1 {
		t.Fatalf("la respuesta de IA debe cachearse, calls=%d", ai.calls)
	}
}

func TestSuggestAIFailureDegradesGracefully(t *testing.T) {
	ai := &fakeNameAI{err: errors.New("timeout")}
	svc, _ := newNameSvc(ai)
	out, err := svc.Suggest(context.Background(), "zzz desconocida", true, "")
	if err != nil {
		t.Fatalf("un fallo de IA no debe ser error: %v", err)
	}
	if out.AIUsed || out.Recommended != nil {
		t.Fatalf("sin IA no hay recomendación: %+v", out)
	}
}

func TestSuggestWithoutAIConfiguredNeverOffersIt(t *testing.T) {
	svc, _ := newNameSvc(nil)
	out, _ := svc.Suggest(context.Background(), "zzz desconocida", true, "")
	if out.AIAvailable || out.AIUsed {
		t.Fatalf("sin back/ai no se ofrece: %+v", out)
	}
}

func TestCandidatesCacheAndStaleFallback(t *testing.T) {
	svc, src := newNameSvc(nil)
	now := time.Date(2026, 12, 5, 10, 0, 0, 0, time.UTC)
	svc.now = func() time.Time { return now }
	ctx := context.Background()

	if _, err := svc.Suggest(ctx, "calculo", false, ""); err != nil {
		t.Fatal(err)
	}
	_, _ = svc.Suggest(ctx, "algebra", false, "")
	if src.catalogCalls != 1 {
		t.Fatalf("debe cachear el catálogo, calls=%d", src.catalogCalls)
	}

	// Vence el TTL y la BD falla: se sigue usando la copia previa.
	now = now.Add(candidatesTTL + time.Second)
	src.catalogErr = errors.New("db down")
	out, err := svc.Suggest(ctx, "calculo 1", false, "")
	if err != nil || out.Recommended == nil {
		t.Fatalf("debe usar la caché vieja: out=%+v err=%v", out, err)
	}

	// Sin caché previa y con la BD caída: error.
	fresh, src2 := newNameSvc(nil)
	src2.catalogErr = errors.New("db down")
	if _, err := fresh.Suggest(ctx, "calculo", false, ""); err == nil {
		t.Fatal("sin caché y sin BD debe fallar")
	}
}

func TestSanitizeAIName(t *testing.T) {
	cases := map[string]string{
		"Cálculo II":                    "Cálculo II",
		"«Álgebra Lineal».":             "Álgebra Lineal",
		"Nombre: Redes de Computadores": "Redes de Computadores",
		"":                              "",
		"esto no es un nombre de ramo porque es una frase demasiado larga": "",
	}
	for in, want := range cases {
		if got := sanitizeAIName(in); got != want {
			t.Errorf("sanitizeAIName(%q) = %q, want %q", in, got, want)
		}
	}
}
