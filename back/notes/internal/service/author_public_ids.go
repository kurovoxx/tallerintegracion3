package service

import (
	"context"
	"log"
	"strings"
	"unicode/utf8"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

// AuthorPublicIDResolver resuelve en lote el código público (Identity
// identity.users.public_id) de los autores de una página de apuntes, para que
// la interfaz muestre ese código y nunca el UUID interno. Lo implementa el
// cliente gRPC de back/notes/internal/identity sobre IdentityService.LookupUsers
// (el mismo mecanismo que usa Social para enriquecer miembros).
type AuthorPublicIDResolver interface {
	// LookupPublicIDs devuelve user_id -> public_id. Los usuarios sin código o
	// inexistentes se omiten del mapa.
	LookupPublicIDs(ctx context.Context, userIDs []string) (map[string]string, error)
}

// SetAuthorPublicIDResolver inyecta el resolvedor de códigos públicos de
// autores. Nil desactiva el enriquecimiento (author_public_id se omite).
func (s *NoteService) SetAuthorPublicIDResolver(r AuthorPublicIDResolver) {
	s.authorPublicIDs = r
}

// AuthorPublicProfileResolver es la capacidad opcional para resolver el perfil
// público seguro del autor en lote (una llamada por página). La implementa el
// cliente Identity; los dobles que solo implementan AuthorPublicIDResolver
// siguen funcionando sin cambios.
type AuthorPublicProfileResolver interface {
	LookupPublicProfiles(ctx context.Context, userIDs []string) (map[string]model.AuthorPublicProfile, error)
}

// SetAuthorPublicProfileResolver inyecta el resolvedor de perfiles públicos de
// autores. Nil deja los campos de perfil vacíos (la UI usa su fallback).
func (s *NoteService) SetAuthorPublicProfileResolver(r AuthorPublicProfileResolver) {
	s.authorPublicProfiles = r
}

const (
	maxAuthorDisplayNameRunes = 100
	maxAuthorPhotoDataURLLen  = 120000
)

func safeAuthorPhotoURL(raw string) string {
	photo := strings.TrimSpace(raw)
	if !strings.HasPrefix(photo, "data:image/") ||
		!strings.Contains(photo, ";base64,") ||
		len(photo) > maxAuthorPhotoDataURLLen {
		return ""
	}
	return photo
}

// resolveAuthorPublicProfiles hace UNA llamada por página (sin N+1) y es
// best-effort: si Identity falla o no está inyectado, devuelve mapa vacío.
// Solo conserva public_id normalizado/válido, display_name acotado y foto
// data URL de miniatura; descarta correo, UUID y cualquier otro dato.
func (s *NoteService) resolveAuthorPublicProfiles(ctx context.Context, userIDs []string) map[string]model.AuthorPublicProfile {
	out := map[string]model.AuthorPublicProfile{}
	if s.authorPublicProfiles == nil || len(userIDs) == 0 {
		return out
	}
	seen := make(map[string]struct{}, len(userIDs))
	ids := make([]string, 0, len(userIDs))
	for _, id := range userIDs {
		id = strings.TrimSpace(id)
		if !utils.ValidateUUID(id) {
			continue
		}
		if _, dup := seen[id]; dup {
			continue
		}
		seen[id] = struct{}{}
		ids = append(ids, id)
	}
	if len(ids) == 0 {
		return out
	}
	got, err := s.authorPublicProfiles.LookupPublicProfiles(ctx, ids)
	if err != nil {
		log.Printf("notes: perfiles públicos de autores no disponibles (autores=%d)", len(ids))
		return out
	}
	for id, profile := range got {
		if _, asked := seen[id]; !asked {
			continue
		}
		code := utils.NormalizePublicID(profile.PublicID)
		if !utils.ValidatePublicID(code) {
			code = ""
		}
		name := strings.TrimSpace(profile.DisplayName)
		if utf8.RuneCountInString(name) > maxAuthorDisplayNameRunes {
			name = ""
		}
		photo := safeAuthorPhotoURL(profile.PhotoURL)
		if code == "" && name == "" && photo == "" {
			continue
		}
		out[id] = model.AuthorPublicProfile{
			PublicID:    code,
			DisplayName: name,
			PhotoURL:    photo,
		}
	}
	return out
}

// GroupNoteAuthorProfiles resuelve en una sola llamada batched los perfiles
// públicos de los autores de una página de notas de grupo.
func (s *NoteService) GroupNoteAuthorProfiles(ctx context.Context, pairs []GroupNote) map[string]model.AuthorPublicProfile {
	if len(pairs) == 0 {
		return map[string]model.AuthorPublicProfile{}
	}
	authors := make([]string, 0, len(pairs))
	for _, p := range pairs {
		if p.Note != nil && strings.TrimSpace(p.Note.UserID) != "" {
			authors = append(authors, p.Note.UserID)
		}
	}
	return s.resolveAuthorPublicProfiles(ctx, authors)
}

// resolveAuthorPublicIDs hace UNA llamada por página (sin N+1) y es
// best-effort: si Identity falla, el listado se entrega igual sin
// author_public_id (la interfaz muestra «Autor» sin código), nunca con el
// UUID como sustituto. No registra identificadores ni datos personales.
func (s *NoteService) resolveAuthorPublicIDs(ctx context.Context, userIDs []string) map[string]string {
	out := map[string]string{}
	if s.authorPublicIDs == nil || len(userIDs) == 0 {
		return out
	}
	seen := make(map[string]struct{}, len(userIDs))
	ids := make([]string, 0, len(userIDs))
	for _, id := range userIDs {
		id = strings.TrimSpace(id)
		if !utils.ValidateUUID(id) {
			continue
		}
		if _, dup := seen[id]; dup {
			continue
		}
		seen[id] = struct{}{}
		ids = append(ids, id)
	}
	if len(ids) == 0 {
		return out
	}
	got, err := s.authorPublicIDs.LookupPublicIDs(ctx, ids)
	if err != nil {
		log.Printf("notes: códigos públicos de autores no disponibles (autores=%d)", len(ids))
		return out
	}
	for id, code := range got {
		code = utils.NormalizePublicID(code)
		if _, asked := seen[id]; asked && utils.ValidatePublicID(code) {
			out[id] = code
		}
	}
	return out
}
