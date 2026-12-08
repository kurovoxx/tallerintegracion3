package model

// Tutor de IA sobre un apunte (tarea 5_4_3).
//
// Contrato interno Notes → AI: Notes valida permisos, descarga el contenido
// real del apunte desde Drive y llama a POST /ai/note-tutor reenviando el JWT
// del usuario (identidad para la cuota) y X-Internal-Key (solo Notes puede
// enviar contenido de apuntes). El front nunca llama a este endpoint.

// Roles admitidos en el historial de la conversación.
const (
	TutorRoleUser      = "user"
	TutorRoleAssistant = "assistant"
)

// NoteTutorTurn es un mensaje previo de la conversación (pregunta del
// estudiante o respuesta del tutor).
type NoteTutorTurn struct {
	Role    string `json:"role"`
	Content string `json:"content"`
	// UsedAttachments (solo respuestas del tutor): archivos que esa
	// respuesta leyó en su turno. Su contenido NO se reenvía.
	UsedAttachments []string `json:"used_attachments,omitempty"`
}

// NoteTutorRequest es el cuerpo de POST /ai/note-tutor.
type NoteTutorRequest struct {
	// NoteID solo se usa para trazabilidad en logs (nunca para leer datos).
	NoteID    string `json:"note_id"`
	NoteTitle string `json:"note_title"`
	// NoteContent es el Markdown del apunte tal como está en Drive (ya
	// recortado por Notes si superaba el límite).
	NoteContent string `json:"note_content"`
	// ContentTruncated indica que Notes recortó el contenido.
	ContentTruncated bool `json:"content_truncated"`
	// ContentTotalChars es la longitud original (en caracteres) del apunte.
	ContentTotalChars int             `json:"content_total_chars"`
	History           []NoteTutorTurn `json:"history"`
	Question          string          `json:"question"`
	// Attachments: PDF e imágenes del apunte que la pregunta necesita. Notes
	// los descargó de Drive, validó el acceso y el consentimiento del
	// usuario; Data viaja en base64. AI los vuelve a validar.
	Attachments []NoteTutorAttachment `json:"attachments,omitempty"`
	// AttachmentManifest: adjuntos del apunte que NO se envían y por qué.
	AttachmentManifest []NoteTutorManifestEntry `json:"attachment_manifest,omitempty"`
}

// NoteTutorAttachment es un adjunto que se envía al modelo.
type NoteTutorAttachment struct {
	Label    string `json:"label"`
	Name     string `json:"name"`
	MimeType string `json:"mime_type"`
	Pages    int    `json:"pages,omitempty"`
	Data     []byte `json:"data"`
}

// NoteTutorManifestEntry describe un adjunto no enviado.
type NoteTutorManifestEntry struct {
	Label    string `json:"label"`
	Name     string `json:"name"`
	MimeType string `json:"mime_type"`
	Status   string `json:"status"`
}

// NoteTutorResponse es la respuesta de POST /ai/note-tutor.
type NoteTutorResponse struct {
	Answer   string `json:"answer"`
	Provider string `json:"provider"` // gemini | mock
	// ContextTruncated: el tutor trabajó con una versión parcial del apunte.
	ContextTruncated  bool `json:"context_truncated"`
	ContextChars      int  `json:"context_chars"`
	ContextTotalChars int  `json:"context_total_chars"`
	// HistoryTurnsUsed: intercambios previos (pregunta+respuesta) enviados.
	HistoryTurnsUsed int `json:"history_turns_used"`
	// AnswerTruncated: la respuesta alcanzó el máximo de tokens de salida.
	AnswerTruncated bool `json:"answer_truncated"`
	// Remaining: preguntas que le quedan al usuario en la ventana de 1 hora.
	Remaining int `json:"remaining"`
	// Limit: preguntas por hora por usuario (para mostrar «19 / 20»).
	Limit int `json:"limit"`
	// QuotaCost: unidades consumidas por esta pregunta (1, o 2 si incluyó
	// adjuntos).
	QuotaCost int `json:"quota_cost"`
	// AttachmentsSent: adjuntos que recibió el modelo.
	AttachmentsSent int `json:"attachments_sent"`
}

// NoteTutorQuota: cuota del tutor del usuario del JWT (GET /ai/note-tutor/quota).
type NoteTutorQuota struct {
	Limit             int `json:"limit"`
	Remaining         int `json:"remaining"`
	RetryAfterSeconds int `json:"retry_after_seconds"`
	NextSlotSeconds   int `json:"next_slot_seconds"`
	WindowSeconds     int `json:"window_seconds"`
}
