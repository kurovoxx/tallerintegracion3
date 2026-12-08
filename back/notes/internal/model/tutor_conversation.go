package model

import "time"

// Historial persistente del tutor de IA (5_4_3; migración notes 009).

// Roles de un mensaje del tutor.
const (
	TutorRoleUser      = "user"
	TutorRoleAssistant = "assistant"
)

// TutorConversation es una conversación de un usuario sobre UN apunte.
// UserID no se serializa: la identidad sale del JWT, nunca del cliente.
type TutorConversation struct {
	ID           string    `json:"id"`
	UserID       string    `json:"-"`
	NoteID       string    `json:"note_id"`
	Title        string    `json:"title"`
	MessageCount int       `json:"message_count"`
	CreatedAt    time.Time `json:"created_at"`
	UpdatedAt    time.Time `json:"updated_at"`
}

// TutorMessage es un mensaje (pregunta o respuesta) de una conversación.
type TutorMessage struct {
	ID             string    `json:"id"`
	ConversationID string    `json:"conversation_id"`
	Role           string    `json:"role"`
	Content        string    `json:"content"`
	CreatedAt      time.Time `json:"created_at"`
	// RequestID es la clave de idempotencia del intercambio (interna).
	RequestID *string `json:"-"`
	// Seq ordena cronológicamente (created_at puede coincidir en una tx).
	Seq int64 `json:"-"`
	// Attachments: solo en respuestas del tutor; qué archivos del apunte
	// necesitó la pregunta y qué pasó con cada uno (metadatos, nunca el
	// contenido). Incluye los «not_needed» para conservar el recuento.
	Attachments []TutorAttachmentRecord `json:"attachments,omitempty"`
}

// TutorAttachmentRecord: estado de un adjunto en una respuesta del tutor.
// Solo metadatos (migración notes 010, columna ai_messages.attachments).
type TutorAttachmentRecord struct {
	ID       string `json:"id"`
	Label    string `json:"label"`
	Name     string `json:"name"`
	MimeType string `json:"mime_type"`
	Status   string `json:"status"`
	Reason   string `json:"reason,omitempty"`
	Pages    int    `json:"pages,omitempty"`
}

// TutorExchangeInput describe un intercambio a guardar de forma atómica:
// la pregunta y su respuesta (solo cuando la IA respondió).
type TutorExchangeInput struct {
	// ConversationID vacío = crear la conversación con este intercambio.
	ConversationID string
	UserID         string
	NoteID         string
	// Title solo se usa al crear la conversación.
	Title     string
	Question  string
	Answer    string
	RequestID string
	AskedAt   time.Time
	// LeaseToken: dueño del turno de la conversación (solo existentes).
	LeaseToken string
	// Attachments: metadatos de los adjuntos, guardados en la respuesta.
	Attachments []TutorAttachmentRecord
}

// TutorConversationKey es la posición keyset de una conversación en el
// listado (updated_at DESC, id DESC).
type TutorConversationKey struct {
	UpdatedAt time.Time
	ID        string
}

// TutorConversationPage es una página del historial de conversaciones.
type TutorConversationPage struct {
	Conversations []*TutorConversation `json:"conversations"`
	// NextCursor: opaco; vacío si no hay más páginas.
	NextCursor string `json:"next_cursor,omitempty"`
}

// TutorMessagePage son los mensajes de una conversación (los más recientes,
// o los anteriores a un cursor) en orden cronológico.
type TutorMessagePage struct {
	Conversation  *TutorConversation `json:"conversation"`
	Messages      []*TutorMessage    `json:"messages"`
	HasMoreBefore bool               `json:"has_more_before"`
	// BeforeCursor: opaco; pide los mensajes anteriores a esta página.
	BeforeCursor string `json:"before_cursor,omitempty"`
}

// TutorExchange es un intercambio guardado.
type TutorExchange struct {
	Conversation *TutorConversation
	Question     *TutorMessage
	Answer       *TutorMessage
}
