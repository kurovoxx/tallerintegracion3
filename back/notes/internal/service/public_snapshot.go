package service

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"fmt"
	"log"
	"strings"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

const (
	publicSnapshotTokenBytes = 32
	maxPublicSnapshotBytes   = 25 * 1024 * 1024
)

// PublicSnapshotStore persiste y recupera copias inmutables de enlaces
// públicos. Nil => la función responde 503 sin afectar al resto de Notes.
type PublicSnapshotStore interface {
	Create(ctx context.Context, snapshot *model.PublicNoteSnapshot) error
	GetByToken(ctx context.Context, token string) (*model.PublicNoteSnapshot, error)
}

func (s *NoteService) SetPublicSnapshotStore(store PublicSnapshotStore) {
	s.publicSnapshots = store
}

// SetPublicViewerBaseURL configura la base del visor estático (Cloudflare
// Pages). Si está vacía, el handler devuelve url vacía y el frontend decide.
func (s *NoteService) SetPublicViewerBaseURL(base string) {
	s.publicViewerURL = strings.TrimRight(strings.TrimSpace(base), "/")
}

// CreatePublicShareLink congela el contenido y los adjuntos actuales del
// apunte en un snapshot inmutable. Solo el autor puede crear el enlace y solo
// si la nota es pública en ese momento.
func (s *NoteService) CreatePublicShareLink(ctx context.Context, userID, noteID string) (*model.PublicShareLink, error) {
	if s.publicSnapshots == nil {
		return nil, newServiceError(utils.ErrServiceUnavailable)
	}
	if !utils.ValidateUUID(noteID) {
		return nil, notFoundNote()
	}
	note, err := s.observedNotesGetByID(ctx, noteID)
	if err != nil {
		return nil, ErrInternalDatabase
	}
	if note == nil {
		return nil, notFoundNote()
	}
	if note.UserID != userID {
		return nil, newServiceErrorMsg(utils.ErrForbidden, "Solo el autor puede crear un enlace público de este apunte")
	}
	if note.Visibility != "public" {
		return nil, newServiceErrorMsg(utils.ErrNoteNotPublic, "Solo los apuntes públicos pueden compartirse por enlace")
	}
	full, err := s.Get(ctx, userID, noteID)
	if err != nil {
		return nil, err
	}
	if full.Content == nil {
		return nil, newServiceErrorMsg(utils.ErrNoteUnavailable, "Nota no disponible en almacenamiento remoto")
	}
	attachments, err := s.snapshotAttachments(ctx, userID, noteID)
	if err != nil {
		return nil, err
	}
	token, err := newPublicSnapshotToken()
	if err != nil {
		return nil, ErrInternalServer
	}
	now := time.Now().UTC()
	snapshot := &model.PublicNoteSnapshot{
		Token:       token,
		NoteID:      note.ID,
		AuthorID:    note.UserID,
		Title:       note.Title,
		Content:     sanitizeSnapshotText(sanitizeMarkdown(*full.Content)),
		Attachments: attachments,
		CreatedAt:   now,
	}
	if err := s.publicSnapshots.Create(ctx, snapshot); err != nil {
		log.Printf("[NOTES] ERROR public snapshot create | note_id=%s content_len=%d attachments=%d error=%v", note.ID, len(snapshot.Content), len(snapshot.Attachments), err)
		return nil, ErrInternalDatabase
	}
	link := &model.PublicShareLink{Token: token, CreatedAt: now}
	if s.publicViewerURL != "" {
		link.URL = s.publicViewerURL + "/n/" + token
	}
	return link, nil
}

// GetPublicSnapshot devuelve el snapshot congelado sin consultar la nota viva
// ni requerir autenticación.
func (s *NoteService) GetPublicSnapshot(ctx context.Context, token string) (*model.PublicNoteSnapshot, error) {
	if s.publicSnapshots == nil {
		return nil, newServiceError(utils.ErrServiceUnavailable)
	}
	token = strings.TrimSpace(token)
	if len(token) < 32 || len(token) > 128 {
		return nil, notFoundNote()
	}
	snapshot, err := s.publicSnapshots.GetByToken(ctx, token)
	if err != nil {
		return nil, ErrInternalDatabase
	}
	if snapshot == nil {
		return nil, notFoundNote()
	}
	return snapshot, nil
}

func (s *NoteService) snapshotAttachments(ctx context.Context, userID, noteID string) ([]model.PublicSnapshotAttachment, error) {
	list, err := s.observedAttachmentsListByNote(ctx, noteID)
	if err != nil {
		return nil, ErrInternalDatabase
	}
	out := make([]model.PublicSnapshotAttachment, 0, len(list))
	total := 0
	for _, att := range list {
		if att == nil {
			continue
		}
		data, contentType, got, err := s.GetAttachmentContent(ctx, userID, noteID, att.ID)
		if err != nil {
			return nil, err
		}
		if got == nil {
			continue
		}
		total += len(data)
		if total > maxPublicSnapshotBytes {
			return nil, newServiceError(utils.ErrFileTooLarge)
		}
		mimeType := strings.TrimSpace(contentType)
		if mimeType == "" {
			mimeType = strings.TrimSpace(got.FileType)
		}
		if mimeType == "" {
			mimeType = "application/octet-stream"
		}
		fileName := ""
		if got.FileName != nil {
			fileName = *got.FileName
		}
		out = append(out, model.PublicSnapshotAttachment{
			ID:            got.ID,
			FileName:      fileName,
			FileType:      mimeType,
			FileSizeBytes: len(data),
			IsInline:      got.IsInline,
			DataURL:       "data:" + mimeType + ";base64," + base64.StdEncoding.EncodeToString(data),
		})
	}
	return out, nil
}

func sanitizeSnapshotText(value string) string {
	value = strings.ToValidUTF8(value, "\uFFFD")
	return strings.ReplaceAll(value, "\x00", "")
}

func newPublicSnapshotToken() (string, error) {
	buf := make([]byte, publicSnapshotTokenBytes)
	if _, err := rand.Read(buf); err != nil {
		return "", fmt.Errorf("generate public snapshot token: %w", err)
	}
	return base64.RawURLEncoding.EncodeToString(buf), nil
}
