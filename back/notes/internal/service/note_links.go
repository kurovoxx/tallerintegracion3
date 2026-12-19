package service

import (
	"log"
	"net/url"
	"strings"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

// SetPublicAppURL configura el origen público de la app Sigma Academy usado
// para construir link_url en shares Link (`<origen>/notes/<uuid>`). Solo se
// acepta un origen http/https sin path, query, fragmento ni credenciales; si
// el valor no es válido se ignora y los handlers omiten link_url para que el
// frontend aplique su fallback.
func (s *NoteService) SetPublicAppURL(base string) {
	trimmed := strings.TrimRight(strings.TrimSpace(base), "/")
	if trimmed == "" {
		s.publicAppURL = ""
		return
	}
	u, err := url.Parse(trimmed)
	if err != nil ||
		(u.Scheme != "http" && u.Scheme != "https") ||
		u.Host == "" ||
		u.User != nil ||
		u.Path != "" ||
		u.RawQuery != "" ||
		u.Fragment != "" {
		log.Printf("notes: PUBLIC_NOTES_APP_URL inválida (%q); se omitirá link_url y el frontend usará su fallback", base)
		s.publicAppURL = ""
		return
	}
	s.publicAppURL = trimmed
}

// GroupNoteLinkURL devuelve `<origen configurado>/notes/<uuid>` para enlaces
// Link. Devuelve "" si no hay origen configurado o el UUID no es canónico: los
// handlers omiten el campo en ese caso para conservar el contrato legacy.
func (s *NoteService) GroupNoteLinkURL(noteID string) string {
	if s.publicAppURL == "" {
		return ""
	}
	id := strings.ToLower(strings.TrimSpace(noteID))
	if len(id) != 36 || !utils.ValidateUUID(id) {
		return ""
	}
	return s.publicAppURL + "/notes/" + id
}
