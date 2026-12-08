package model

import "time"

// TutorAttachmentConsent: consentimiento del usuario para que el Tutor IA
// envíe PDF e imágenes del apunte a Google Gemini (migración notes 010).
type TutorAttachmentConsent struct {
	UserID    string     `json:"-"`
	Version   string     `json:"version"`
	GrantedAt time.Time  `json:"granted_at"`
	RevokedAt *time.Time `json:"revoked_at,omitempty"`
}

// ActiveFor indica si el consentimiento está vigente para la versión del
// aviso que usa Notes (un aviso nuevo exige volver a aceptar).
func (c *TutorAttachmentConsent) ActiveFor(version string) bool {
	return c != nil && c.RevokedAt == nil && c.Version == version
}
