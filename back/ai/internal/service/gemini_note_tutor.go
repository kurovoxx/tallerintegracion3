package service

import (
	"bytes"
	"context"
	"encoding/base64"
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
//   - thinkingConfig.thinkingLevel configurable (por defecto "low"): menos
//     latencia y menos tokens de pensamiento, que cuentan dentro de
//     maxOutputTokens;
//   - presupuesto total de la operación (41 s) y timeout por intento (35 s).
//     Como máximo UN reintento y solo si Gemini respondió 503 (alta demanda,
//     petición no procesada) y queda tiempo útil dentro del presupuesto. Un
//     timeout, un error de red o una cancelación nunca se reintentan, para no
//     pagar dos veces una petición que pudo haberse procesado.
//
// Cada intento deja una línea de log estructurada (intento, duración, estado
// HTTP, resultado, versión de modelo y tokens) SIN la clave, el apunte, la
// pregunta ni la respuesta.

const geminiDefaultBaseURL = "https://generativelanguage.googleapis.com"

// Valores por defecto del tutor (sobrescribibles por configuración).
const (
	defaultTutorAttemptTimeout = 35 * time.Second
	defaultTutorTotalTimeout   = 41 * time.Second
	defaultTutorThinkingLevel  = "low"
	defaultTutorRetryBackoff   = time.Second
	// defaultTutorMinRetryWindow: tiempo mínimo que debe quedar en el
	// presupuesto (después de la espera) para que un reintento tenga sentido.
	defaultTutorMinRetryWindow = 10 * time.Second
)

// ThinkingLevelModelDefault: no se envía thinkingConfig (el modelo usa su
// nivel por defecto).
const ThinkingLevelModelDefault = "default"

// ValidThinkingLevels son los niveles de pensamiento admitidos por Gemini 3.x
// en REST (minúsculas) más "default" (no enviar thinkingConfig).
var ValidThinkingLevels = []string{"minimal", "low", "medium", "high", ThinkingLevelModelDefault}

// tutorLogf es el destino de los logs del tutor (reemplazable en pruebas).
var tutorLogf = log.Printf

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
	Temperature     float64               `json:"temperature"`
	MaxOutputTokens int                   `json:"maxOutputTokens"`
	ThinkingConfig  *geminiThinkingConfig `json:"thinkingConfig,omitempty"`
}

// geminiThinkingConfig: REST v1beta generationConfig.thinkingConfig. Solo se
// envía thinkingLevel (enviar también thinkingBudget devuelve 400).
type geminiThinkingConfig struct {
	ThinkingLevel string `json:"thinkingLevel"`
}

type geminiChatPart struct {
	Text    string `json:"text"`
	Thought bool   `json:"thought,omitempty"`
}

type geminiUsageMetadata struct {
	PromptTokenCount     int `json:"promptTokenCount"`
	CandidatesTokenCount int `json:"candidatesTokenCount"`
	ThoughtsTokenCount   int `json:"thoughtsTokenCount"`
	TotalTokenCount      int `json:"totalTokenCount"`
}

type geminiChatResponse struct {
	Candidates []struct {
		Content struct {
			Parts []geminiChatPart `json:"parts"`
		} `json:"content"`
		FinishReason string `json:"finishReason"`
	} `json:"candidates"`
	PromptFeedback *struct {
		BlockReason string `json:"blockReason"`
	} `json:"promptFeedback,omitempty"`
	UsageMetadata *geminiUsageMetadata `json:"usageMetadata,omitempty"`
	ModelVersion  string               `json:"modelVersion,omitempty"`
	Error         *geminiError         `json:"error,omitempty"`
}

// NormalizeThinkingLevel valida el nivel configurado. Vacío = "low"; un valor
// no admitido también vuelve a "low" (ok=false para poder avisar).
func NormalizeThinkingLevel(level string) (string, bool) {
	l := strings.ToLower(strings.TrimSpace(level))
	if l == "" {
		return defaultTutorThinkingLevel, true
	}
	for _, v := range ValidThinkingLevels {
		if l == v {
			return l, true
		}
	}
	return defaultTutorThinkingLevel, false
}

// buildGeminiTutorRequest traduce la petición preparada al formato de Gemini.
func buildGeminiTutorRequest(p PreparedNoteTutor, maxOutputTokens int, thinkingLevel string) geminiChatRequest {
	contents := make([]geminiRoleContent, 0, len(p.History)+1)
	for _, t := range p.History {
		role := "user"
		if t.Role == model.TutorRoleAssistant {
			role = "model"
		}
		parts := []geminiPart{{Text: t.Content}}
		if role == "model" && len(t.UsedAttachments) > 0 {
			// Solo metadatos: el contenido de esos archivos no se reenvía.
			parts = append([]geminiPart{{Text: usedAttachmentsNote(t.UsedAttachments)}}, parts...)
		}
		contents = append(contents, geminiRoleContent{Role: role, Parts: parts})
	}
	tag := randomTag()
	contents = append(contents, geminiRoleContent{Role: "user", Parts: tutorQuestionParts(p, tag)})
	gen := geminiChatGenerationCfg{Temperature: 0.3, MaxOutputTokens: maxOutputTokens}
	if level, _ := NormalizeThinkingLevel(thinkingLevel); level != ThinkingLevelModelDefault {
		gen.ThinkingConfig = &geminiThinkingConfig{ThinkingLevel: level}
	}
	return geminiChatRequest{
		SystemInstruction: &geminiContent{Parts: []geminiPart{{Text: buildTutorSystemInstruction(p, tag)}}},
		Contents:          contents,
		GenerationConfig:  gen,
	}
}

// tutorTimings resuelve los tiempos efectivos (configuración o defaults).
func (s *GeminiAIService) tutorTimings() (attempt, total, backoff, minRetry time.Duration) {
	attempt, total = s.cfg.NoteTutorTimeout, s.cfg.NoteTutorTotalTimeout
	if attempt <= 0 {
		attempt = defaultTutorAttemptTimeout
	}
	if total <= 0 {
		total = defaultTutorTotalTimeout
	}
	if attempt > total {
		attempt = total
	}
	backoff, minRetry = s.retryBackoff, s.minRetryWindow
	if backoff <= 0 {
		backoff = defaultTutorRetryBackoff
	}
	if minRetry <= 0 {
		minRetry = defaultTutorMinRetryWindow
	}
	return attempt, total, backoff, minRetry
}

// attemptResult es el resultado de un intento contra Gemini.
type attemptResult struct {
	answer, finish string
	status         int
	outcome        string // exito | timeout | red | cancelado | alta_demanda | error_proveedor
	err            error
	usage          *geminiUsageMetadata
	modelVersion   string
	trace          *attemptTrace // fases HTTP del intento (diagnóstico)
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
	attemptTimeout, total, backoff, minRetry := s.tutorTimings()
	body, err := json.Marshal(buildGeminiTutorRequest(p, maxTokens, s.cfg.NoteTutorThinkingLevel))
	if err != nil {
		return model.NoteTutorResponse{}, fmt.Errorf("%w: serializar petición", ErrTutorProvider)
	}
	// Tamaño real de la petición (base64 + texto + instrucciones) contra el
	// máximo de Gemini: si lo supera, no se envía.
	if limit := s.cfg.NoteTutorMaxGeminiRequestBytes; limit > 0 && len(body) > limit {
		return model.NoteTutorResponse{}, fmt.Errorf("%w: %d bytes > %d", ErrTutorRequestTooLarge, len(body), limit)
	}
	base := s.baseURL
	if base == "" {
		base = geminiDefaultBaseURL
	}
	url := strings.TrimRight(base, "/") + "/v1beta/models/" + s.cfg.GeminiModel + ":generateContent"

	// Presupuesto total: ningún intento (ni la espera entre ellos) lo excede.
	opCtx, cancel := context.WithTimeout(ctx, total)
	defer cancel()
	deadline, _ := opCtx.Deadline()

	var last attemptResult
	sawOverload := false
	for attempt := 1; attempt <= 2; attempt++ {
		if attempt == 2 {
			// Solo se llega aquí tras un 503. ¿Queda tiempo útil?
			if time.Until(deadline)-backoff < minRetry {
				tutorLogf("tutor: note=%s reintento=omitido motivo=presupuesto_insuficiente restante_ms=%d", p.NoteID, time.Until(deadline).Milliseconds())
				break
			}
			timer := time.NewTimer(backoff)
			select {
			case <-opCtx.Done():
				timer.Stop()
				return model.NoteTutorResponse{}, ctxError(ctx)
			case <-timer.C:
			}
		}
		perAttempt := attemptTimeout
		if remaining := time.Until(deadline); remaining < perAttempt {
			perAttempt = remaining
		}
		start := time.Now()
		last = s.tutorAttempt(opCtx, ctx, url, body, perAttempt)
		elapsed := time.Since(start)
		s.logAttempt(p, attempt, elapsed, last)
		if last.trace != nil {
			tutorLogf("%s", last.trace.line(p.NoteID, attempt, last.outcome, last.status, elapsed))
		}
		if last.err == nil {
			return model.NoteTutorResponse{
				Answer:            last.answer,
				Provider:          "gemini",
				ContextTruncated:  p.ContextTruncated,
				ContextChars:      p.ContextChars,
				ContextTotalChars: p.ContextTotalChars,
				HistoryTurnsUsed:  p.HistoryTurns(),
				AnswerTruncated:   last.finish == "MAX_TOKENS",
			}, nil
		}
		if last.outcome != "alta_demanda" {
			break
		}
		sawOverload = true
	}
	// Un timeout del reintento tras un 503 se informa como alta demanda: la
	// causa real es la saturación del proveedor, no la aplicación.
	if sawOverload && errors.Is(last.err, ErrTutorTimeout) {
		return model.NoteTutorResponse{}, fmt.Errorf("%w: 503 seguido de timeout", ErrTutorOverloaded)
	}
	return model.NoteTutorResponse{}, last.err
}

// ctxError traduce el fin de un contexto: cancelación del llamante (Notes o
// el cliente se fueron) o presupuesto agotado.
func ctxError(parent context.Context) error {
	if errors.Is(parent.Err(), context.Canceled) {
		return ErrTutorCanceled
	}
	return ErrTutorTimeout
}

// tutorAttempt hace un intento con su propio timeout dentro de opCtx.
// parent es el contexto de la petición (para distinguir cancelaciones).
func (s *GeminiAIService) tutorAttempt(opCtx, parent context.Context, url string, body []byte, timeout time.Duration) attemptResult {
	trace := newAttemptTrace()
	r := s.tutorAttemptTraced(opCtx, parent, url, body, timeout, trace)
	r.trace = trace
	return r
}

// tutorAttemptTraced ejecuta el intento con la instrumentación httptrace
// enganchada a su contexto (mismo cliente y mismo timeout).
func (s *GeminiAIService) tutorAttemptTraced(opCtx, parent context.Context, url string, body []byte, timeout time.Duration, trace *attemptTrace) attemptResult {
	ctx, cancel := context.WithTimeout(opCtx, timeout)
	defer cancel()
	ctx = trace.withTrace(ctx)
	ended := func() attemptResult {
		if errors.Is(parent.Err(), context.Canceled) {
			return attemptResult{outcome: "cancelado", err: ErrTutorCanceled}
		}
		return attemptResult{outcome: "timeout", err: ErrTutorTimeout}
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		return attemptResult{outcome: "error_proveedor", err: fmt.Errorf("%w: crear petición", ErrTutorProvider)}
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("x-goog-api-key", s.cfg.GeminiAPIKey)

	resp, err := s.httpClient.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return ended()
		}
		return attemptResult{outcome: "red", err: fmt.Errorf("%w: red", ErrTutorUnavailable)}
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		if ctx.Err() != nil {
			r := ended()
			r.status = resp.StatusCode
			return r
		}
		return attemptResult{status: resp.StatusCode, outcome: "red", err: fmt.Errorf("%w: leer respuesta", ErrTutorUnavailable)}
	}
	trace.bodyRead()

	status := resp.StatusCode
	switch {
	case status == http.StatusServiceUnavailable:
		tutorLogf("tutor: Gemini estado=503 detalle=%q", s.redact(sanitizeGeminiError(status, raw)))
		return attemptResult{status: status, outcome: "alta_demanda", err: fmt.Errorf("%w: Gemini 503", ErrTutorOverloaded)}
	case status == http.StatusTooManyRequests || status >= 500:
		tutorLogf("tutor: Gemini estado=%d detalle=%q", status, s.redact(sanitizeGeminiError(status, raw)))
		return attemptResult{status: status, outcome: "error_proveedor", err: fmt.Errorf("%w: Gemini %d", ErrTutorUnavailable, status)}
	case status != http.StatusOK:
		tutorLogf("tutor: Gemini estado=%d detalle=%q", status, s.redact(sanitizeGeminiError(status, raw)))
		return attemptResult{status: status, outcome: "error_proveedor", err: fmt.Errorf("%w: Gemini %d", ErrTutorProvider, status)}
	}

	var gr geminiChatResponse
	if err := json.Unmarshal(raw, &gr); err != nil {
		return attemptResult{status: status, outcome: "error_proveedor", err: fmt.Errorf("%w: respuesta no JSON", ErrTutorProvider)}
	}
	res := attemptResult{status: status, usage: gr.UsageMetadata, modelVersion: gr.ModelVersion}
	fail := func(detail string) attemptResult {
		res.outcome, res.err = "error_proveedor", fmt.Errorf("%w: %s", ErrTutorProvider, detail)
		return res
	}
	if gr.Error != nil {
		return fail(fmt.Sprintf("error en respuesta (%d)", gr.Error.Code))
	}
	if gr.PromptFeedback != nil && gr.PromptFeedback.BlockReason != "" {
		return fail("bloqueada (" + gr.PromptFeedback.BlockReason + ")")
	}
	if len(gr.Candidates) == 0 {
		return fail("sin candidatos")
	}
	res.finish = gr.Candidates[0].FinishReason
	var b strings.Builder
	for _, part := range gr.Candidates[0].Content.Parts {
		if part.Thought { // resúmenes de pensamiento: nunca se muestran
			continue
		}
		b.WriteString(part.Text)
	}
	res.answer = strings.TrimSpace(b.String())
	if res.answer == "" {
		return fail("sin texto (finishReason=" + res.finish + ")")
	}
	res.outcome = "exito"
	return res
}

// logAttempt deja una línea estructurada por intento. Nunca incluye la clave,
// el apunte, la pregunta ni la respuesta.
func (s *GeminiAIService) logAttempt(p PreparedNoteTutor, attempt int, d time.Duration, r attemptResult) {
	var b strings.Builder
	traza := "-"
	if r.trace != nil {
		traza = r.trace.id
	}
	fmt.Fprintf(&b, "tutor: note=%s intento=%d traza=%s resultado=%s estado=%d duracion_ms=%d modelo_configurado=%s",
		p.NoteID, attempt, traza, r.outcome, r.status, d.Milliseconds(), s.cfg.GeminiModel)
	if len(p.Attachments) > 0 {
		bytes := 0
		for _, a := range p.Attachments {
			bytes += len(a.Data)
		}
		fmt.Fprintf(&b, " adjuntos=%d adjuntos_kb=%d tokens_adjuntos_est=%d", len(p.Attachments), bytes/1024, p.MediaTokens)
	}
	if r.modelVersion != "" {
		fmt.Fprintf(&b, " modelo_respuesta=%s", r.modelVersion)
	}
	if r.finish != "" {
		fmt.Fprintf(&b, " finish=%s", r.finish)
	}
	if u := r.usage; u != nil {
		fmt.Fprintf(&b, " tokens_prompt=%d tokens_respuesta=%d tokens_pensamiento=%d tokens_total=%d",
			u.PromptTokenCount, u.CandidatesTokenCount, u.ThoughtsTokenCount, u.TotalTokenCount)
	}
	tutorLogf("%s", b.String())
}

// redact elimina la API key de un texto destinado al log (defensa por si el
// proveedor la repitiera en un mensaje de error).
func (s *GeminiAIService) redact(msg string) string {
	if s.cfg.GeminiAPIKey == "" {
		return msg
	}
	return strings.ReplaceAll(msg, s.cfg.GeminiAPIKey, "[REDACTADA]")
}

// tutorQuestionParts arma el mensaje actual del estudiante: primero los
// adjuntos (cada uno delimitado y etiquetado, como datos) y al final la
// pregunta. Solo esta pregunta lleva adjuntos: el historial previo es texto.
func tutorQuestionParts(p PreparedNoteTutor, tag string) []geminiPart {
	parts := make([]geminiPart, 0, len(p.Attachments)*3+1)
	for _, a := range p.Attachments {
		desc := fmt.Sprintf("<<<ADJUNTO_%s %s «%s» (%s", tag, a.Label, a.Name, a.MimeType)
		if a.Pages > 0 {
			desc += fmt.Sprintf(", %d páginas", a.Pages)
		}
		desc += ")>>>"
		parts = append(parts,
			geminiPart{Text: desc},
			geminiPart{InlineData: &geminiInlineData{MimeType: a.MimeType, Data: base64.StdEncoding.EncodeToString(a.Data)}},
			geminiPart{Text: "<<<FIN_ADJUNTO_" + tag + ">>>"},
		)
	}
	question := p.Question
	if len(p.Attachments) > 0 {
		question = "Pregunta del estudiante: " + question
	}
	return append(parts, geminiPart{Text: question})
}
