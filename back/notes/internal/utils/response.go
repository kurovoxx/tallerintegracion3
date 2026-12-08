package utils

import (
	"net/http"

	"github.com/gin-gonic/gin"
)

type APIError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

type ErrorResponse struct {
	Error APIError `json:"error"`
}

func RespondError(c *gin.Context, status int, code, message string) {
	c.JSON(status, ErrorResponse{
		Error: APIError{Code: code, Message: message},
	})
}

func RespondSuccess(c *gin.Context, status int, payload interface{}) {
	c.JSON(status, payload)
}

const (
	ErrBadRequest        = "bad_request"
	ErrUnauthorized      = "unauthorized"
	ErrForbidden         = "forbidden"
	ErrNotFound          = "not_found"
	ErrConflict          = "conflict"
	ErrPayloadTooLarge   = "payload_too_large"
	ErrInternal          = "internal_error"
	ErrInvalidTitle      = "invalid_title"
	ErrInvalidVisibility = "invalid_visibility"
	ErrInvalidSubjectID  = "invalid_subject_id"
	ErrInvalidToken      = "invalid_token"
	ErrTokenExpired      = "token_expired"
	ErrAlreadySaved      = "already_saved"
	ErrAlreadyLiked      = "already_liked"
	ErrNotLiked          = "not_liked"
	ErrNoteUnavailable   = "note_unavailable"
	// ErrNoteDeleted: el autor borró el apunte (lápida en notes.note_tombstones).
	// Se responde 410 Gone solo a quien podía verlo (público o guardado).
	ErrNoteDeleted = "note_deleted"
	// ErrAlreadyShared: la nota ya está compartida en ese grupo (409).
	ErrAlreadyShared = "already_shared"
	// ErrAlreadyCopied: el usuario ya tiene un clon vivo de ese apunte (409).
	ErrAlreadyCopied = "already_copied"
	// ErrDriveNotConnected: la operación necesita el Google Drive propio y la
	// cuenta no lo tiene conectado (o la conexión ya no es válida) (403).
	ErrDriveNotConnected = "drive_not_connected"
	// ErrCopyInProgress: ya hay una copia de ese apunte en curso para el
	// usuario (409); no es una copia terminada.
	ErrCopyInProgress = "copy_in_progress"
	// ErrCannotSaveOwn: el autor intenta guardar su propio apunte (409). Sus
	// apuntes ya están en «Mis apuntes»; guardarlos no tiene sentido.
	ErrCannotSaveOwn = "cannot_save_own_note"
	// ErrNoteNotPublic: el autor intenta crear un enlace público de un apunte privado.
	ErrNoteNotPublic     = "note_not_public"
	ErrFileTooLarge      = "file_too_large"
	ErrInvalidAccessMode = "invalid_access_mode"
	ErrRateLimited       = "rate_limited"
	// Tutor multimodal (adjuntos del apunte).
	ErrAttachmentConsentRequired = "attachment_consent_required"
	ErrAttachmentClarification   = "attachment_clarification_required"
	ErrAttachmentsUnavailable    = "ai_attachments_unavailable"
	ErrConsentVersionOutdated    = "consent_version_outdated"
	ErrInvalidAttachment         = "invalid_attachment"
	// ErrUnsupportedMediaType: el contenido real del archivo no pertenece a la
	// whitelist estricta de adjuntos (image/jpeg, image/png, application/pdf).
	ErrUnsupportedMediaType = "unsupported_media_type"
	// ErrServiceUnavailable: una dependencia servicio-a-servicio (Identity) no
	// respondió; el cliente puede reintentar más tarde.
	ErrServiceUnavailable = "service_unavailable"

	// Tutor de IA sobre apuntes (5_4_3). El estado HTTP lo fija el propio
	// error del tutor (service.TutorError).
	ErrQuestionRequired = "question_required" // 400
	ErrQuestionTooLong  = "question_too_long" // 400
	ErrInvalidHistory   = "invalid_history"   // 400
	ErrNoteEmpty        = "note_empty"        // 422
	ErrAIUnavailable    = "ai_unavailable"    // 503
	ErrAITimeout        = "ai_timeout"        // 504
	ErrAIProvider       = "ai_provider_error" // 502
	ErrAIOverloaded     = "ai_overloaded"     // 503: Gemini con alta demanda

	// Historial persistente del tutor (migración notes 009).
	ErrConversationNotFound = "conversation_not_found" // 404
	ErrConversationBusy     = "conversation_busy"      // 409: pregunta anterior en curso
	ErrInvalidRequestID     = "invalid_request_id"     // 400
	ErrAIHistoryUnavailable = "ai_history_unavailable" // 503: migración 009 pendiente
	ErrAIHistorySaveFailed  = "ai_history_save_failed" // 500
)

func MessageForCode(code string) string {
	switch code {
	case ErrInvalidTitle:
		return "Título requerido (1-255 caracteres)"
	case ErrInvalidVisibility:
		return "Visibilidad debe ser public o private"
	case ErrInvalidSubjectID:
		return "subject_id debe ser un UUID válido"
	case ErrInvalidAccessMode:
		return "access_mode debe ser link o restricted"
	case ErrUnauthorized:
		return "No autorizado: token ausente, inválido o expirado"
	case ErrForbidden:
		return "Acceso denegado"
	case ErrNotFound:
		return "Recurso no encontrado"
	case ErrConflict:
		return "Conflicto"
	case ErrAlreadySaved:
		return "Nota ya guardada"
	case ErrAlreadyLiked:
		return "Nota ya likeada"
	case ErrNoteUnavailable:
		return "Nota no disponible en almacenamiento remoto"
	case ErrNoteDeleted:
		return "Apunte no disponible (eliminado por el autor)"
	case ErrAlreadyShared:
		return "Este apunte ya está compartido en este grupo"
	case ErrAlreadyCopied:
		return "Ya copiaste este apunte a tus apuntes"
	case ErrDriveNotConnected:
		return "Para copiar apuntes de otros usuarios necesitas conectar tu Google Drive"
	case ErrCopyInProgress:
		return "Ya estamos copiando este apunte; aparecerá en tus apuntes al terminar"
	case ErrCannotSaveOwn:
		return "No puedes guardar tus propios apuntes"
	case ErrNoteNotPublic:
		return "Solo los apuntes públicos pueden compartirse por enlace"
	case ErrFileTooLarge:
		return "Archivo muy grande"
	case ErrRateLimited:
		return "Demasiadas solicitudes"
	case ErrUnsupportedMediaType:
		return "Tipo de archivo no permitido"
	case ErrServiceUnavailable:
		return "Servicio no disponible temporalmente"
	default:
		return "Error"
	}
}

func StatusForCode(code string) int {
	switch code {
	case ErrInvalidTitle, ErrInvalidVisibility, ErrInvalidSubjectID, ErrInvalidAccessMode, ErrBadRequest:
		return http.StatusBadRequest
	case ErrUnauthorized, ErrInvalidToken, ErrTokenExpired:
		return http.StatusUnauthorized
	case ErrForbidden, ErrDriveNotConnected:
		return http.StatusForbidden
	case ErrNotFound, ErrNoteUnavailable:
		return http.StatusNotFound
	case ErrConflict, ErrAlreadySaved, ErrAlreadyLiked, ErrAlreadyShared, ErrAlreadyCopied, ErrCannotSaveOwn, ErrCopyInProgress, ErrNoteNotPublic:
		return http.StatusConflict
	case ErrNoteDeleted:
		return http.StatusGone
	case ErrFileTooLarge, ErrPayloadTooLarge:
		return http.StatusRequestEntityTooLarge
	case ErrUnsupportedMediaType:
		return http.StatusUnsupportedMediaType
	case ErrRateLimited:
		return http.StatusTooManyRequests
	case ErrServiceUnavailable:
		return http.StatusServiceUnavailable
	default:
		return http.StatusInternalServerError
	}
}
