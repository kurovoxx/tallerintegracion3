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

// Códigos de error según agentApiContract.md (vigente sin rol global)
const (
	ErrInvalidEmail       = "invalid_email"
	ErrWeakPassword       = "weak_password"
	ErrEmailTaken         = "email_taken"
	ErrInvalidDisplayName = "invalid_display_name"
	ErrInvalidVisibility  = "invalid_visibility"
	ErrInvalidCareer      = "invalid_career"
	ErrInvalidCredentials = "invalid_credentials"
	ErrUnauthorized       = "unauthorized"
	ErrForbidden          = "forbidden"
	ErrInvalidToken       = "invalid_token"
	ErrTokenExpired       = "token_expired"
	ErrEmailMismatch      = "email_mismatch"
	ErrInvalidRedirect    = "invalid_redirect_uri"
	ErrUserNotFound       = "user_not_found"
	ErrEmailNotVerified   = "email_not_verified"
	// Panel de administración de plataforma (5_2_1).
	ErrAccountSuspended      = "account_suspended"
	ErrPlatformAdminRequired = "platform_admin_required"
	ErrInvalidAdminUpdate    = "invalid_admin_update"
	ErrAdminSelfChange       = "admin_self_change"
	ErrCannotSuspendAdmin    = "cannot_suspend_admin"
)

func MessageForCode(code string) string {
	switch code {
	case ErrInvalidEmail:
		return "Formato de email inválido"
	case ErrWeakPassword:
		return "La contraseña no cumple la política mínima (mín 8 caracteres, al menos una letra y un dígito)"
	case ErrEmailTaken:
		return "Email ya registrado"
	case ErrInvalidDisplayName:
		return "display_name requerido (1-100 caracteres, no vacío)"
	case ErrInvalidVisibility:
		return "visibility debe ser public o private"
	case ErrInvalidCareer:
		return "career excede 200 caracteres"
	case ErrInvalidCredentials:
		return "Credenciales inválidas"
	case ErrUnauthorized:
		return "No autorizado: token ausente, inválido o expirado"
	case ErrForbidden:
		return "Acceso denegado: rol insuficiente"
	case ErrInvalidToken:
		return "Token inválido"
	case ErrTokenExpired:
		return "Token expirado"
	case ErrEmailMismatch:
		return "El correo declarado no coincide con la cuenta de Google conectada"
	case ErrInvalidRedirect:
		return "redirect_uri no permitido para este cliente"
	case ErrUserNotFound:
		return "Usuario no encontrado"
	case ErrAccountSuspended:
		return "Tu cuenta está suspendida. Contacta a un administrador."
	case ErrPlatformAdminRequired:
		return "Se requiere rol de administrador de plataforma"
	case ErrInvalidAdminUpdate:
		return "Cambio inválido: platform_role debe ser user|admin y status active|suspended"
	case ErrAdminSelfChange:
		return "No puedes cambiar tu propio rol ni estado"
	case ErrCannotSuspendAdmin:
		return "Quita el rol de administrador antes de suspender esta cuenta"
	case ErrEmailNotVerified:
		return "Confirma tu correo para iniciar sesión. Revisa tu bandeja de entrada o solicita un nuevo correo de confirmación."
	default:
		return "Error"
	}
}

// Helper para mapear errores de Service a HTTP status
func StatusForCode(code string) int {
	switch code {
	case ErrInvalidEmail, ErrWeakPassword, ErrInvalidDisplayName, ErrInvalidVisibility,
		ErrInvalidCareer, ErrEmailMismatch, ErrInvalidRedirect:
		return http.StatusBadRequest
	case ErrEmailTaken, ErrAdminSelfChange, ErrCannotSuspendAdmin:
		return http.StatusConflict
	case ErrInvalidAdminUpdate:
		return http.StatusBadRequest
	case ErrAccountSuspended, ErrPlatformAdminRequired:
		return http.StatusForbidden
	case ErrInvalidCredentials, ErrUnauthorized, ErrInvalidToken, ErrTokenExpired:
		return http.StatusUnauthorized
	case ErrForbidden, ErrEmailNotVerified:
		return http.StatusForbidden
	case ErrUserNotFound:
		return http.StatusNotFound
	default:
		return http.StatusInternalServerError
	}
}
