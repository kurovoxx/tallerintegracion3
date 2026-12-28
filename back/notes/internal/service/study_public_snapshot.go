package service

import (
	"context"
	"encoding/base64"
	"log"
	"strings"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/drive"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

// StudyPublicSnapshotStore persiste y recupera copias inmutables de sets de
// flashcards compartidos por enlace público. Nil => la función responde 503.
type StudyPublicSnapshotStore interface {
	Create(ctx context.Context, snapshot *model.PublicFlashcardSnapshot) error
	GetByToken(ctx context.Context, token string) (*model.PublicFlashcardSnapshot, error)
}

func (s *StudyService) SetPublicSnapshotStore(store StudyPublicSnapshotStore) {
	s.publicSnapshots = store
}

// SetPublicViewerBaseURL configura la base del visor estático (Cloudflare
// Pages). Si está vacía, el handler devuelve url vacía y el frontend decide.
func (s *StudyService) SetPublicViewerBaseURL(base string) {
	s.publicViewerURL = strings.TrimRight(strings.TrimSpace(base), "/")
}

// CreatePublicShareLink congela el set actual (texto e imágenes embebidas) en
// un snapshot inmutable. Solo el dueño del set puede crear el enlace.
func (s *StudyService) CreatePublicShareLink(ctx context.Context, userID, setID string) (*model.StudyPublicShareLink, error) {
	if s.publicSnapshots == nil {
		return nil, newServiceError(utils.ErrServiceUnavailable)
	}
	if !utils.ValidateUUID(setID) {
		return nil, newServiceErrorMsg(utils.ErrNotFound, "Set de flashcards no encontrado")
	}
	set, err := s.repo.GetSet(ctx, userID, setID)
	if err != nil {
		return nil, studyRepoError(err)
	}
	if len(set.Cards) == 0 {
		return nil, newServiceErrorMsg(utils.ErrBadRequest, "El set no tiene tarjetas para compartir")
	}
	cards := make([]model.PublicFlashcardCard, 0, len(set.Cards))
	totalImageBytes := 0
	for _, card := range set.Cards {
		frontURL, frontBytes, err := s.snapshotCardImage(ctx, userID, card.FrontImageFileID)
		if err != nil {
			return nil, err
		}
		totalImageBytes += frontBytes
		if totalImageBytes > maxStudyPublicSnapshotBytes {
			return nil, newServiceError(utils.ErrFileTooLarge)
		}
		backURL, backBytes, err := s.snapshotCardImage(ctx, userID, card.BackImageFileID)
		if err != nil {
			return nil, err
		}
		totalImageBytes += backBytes
		if totalImageBytes > maxStudyPublicSnapshotBytes {
			return nil, newServiceError(utils.ErrFileTooLarge)
		}
		cardType := strings.TrimSpace(card.CardType)
		if cardType == "" {
			cardType = model.StudyCardTypeStandard
		}
		publicCard := model.PublicFlashcardCard{
			FrontContent:      sanitizeStudySnapshotText(sanitizeMarkdown(card.FrontContent)),
			BackContent:       sanitizeStudySnapshotText(sanitizeMarkdown(card.BackContent)),
			FrontImageDataURL: frontURL,
			BackImageDataURL:  backURL,
			CardType:          cardType,
		}
		if cardType == model.StudyCardTypeDiagram {
			hotspots := make([]model.DiagramHotspot, 0, len(card.Hotspots))
			for _, h := range card.Hotspots {
				hotspots = append(hotspots, model.DiagramHotspot{
					ID:   sanitizeStudySnapshotText(h.ID),
					X:    h.X,
					Y:    h.Y,
					DX:   h.DX,
					DY:   h.DY,
					Text: sanitizeStudySnapshotText(sanitizeMarkdown(h.Text)),
				})
			}
			publicCard.Hotspots = hotspots
		}
		cards = append(cards, publicCard)
	}
	token, err := newStudyPublicSnapshotToken()
	if err != nil {
		return nil, ErrInternalServer
	}
	now := time.Now().UTC()
	snapshot := &model.PublicFlashcardSnapshot{
		Token:     token,
		SetID:     set.ID,
		AuthorID:  userID,
		Title:     sanitizeStudySnapshotText(set.Name),
		Cards:     cards,
		CreatedAt: now,
	}
	if err := s.publicSnapshots.Create(ctx, snapshot); err != nil {
		log.Printf("[NOTES] ERROR public flashcard snapshot create | set_id=%s cards=%d error=%v", set.ID, len(cards), err)
		return nil, ErrInternalDatabase
	}
	link := &model.StudyPublicShareLink{Token: token, CreatedAt: now}
	if s.publicViewerURL != "" {
		link.URL = s.publicViewerURL + "/f/" + token
	}
	return link, nil
}

// GetPublicFlashcardSnapshot devuelve el snapshot congelado sin consultar el
// set vivo ni requerir autenticación.
func (s *StudyService) GetPublicFlashcardSnapshot(ctx context.Context, token string) (*model.PublicFlashcardSnapshot, error) {
	if s.publicSnapshots == nil {
		return nil, newServiceError(utils.ErrServiceUnavailable)
	}
	token = strings.TrimSpace(token)
	if len(token) < 32 || len(token) > 128 {
		return nil, newServiceErrorMsg(utils.ErrNotFound, "Enlace de flashcards no encontrado")
	}
	snapshot, err := s.publicSnapshots.GetByToken(ctx, token)
	if err != nil {
		return nil, ErrInternalDatabase
	}
	if snapshot == nil {
		return nil, newServiceErrorMsg(utils.ErrNotFound, "Enlace de flashcards no encontrado")
	}
	return snapshot, nil
}

func (s *StudyService) snapshotCardImage(ctx context.Context, userID string, fileID *string) (string, int, error) {
	if fileID == nil || strings.TrimSpace(*fileID) == "" {
		return "", 0, nil
	}
	if s.drive == nil {
		return "", 0, ErrDriveUnavailable
	}
	driveCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	data, contentType, err := s.drive.DownloadAttachment(driveCtx, userID, strings.TrimSpace(*fileID))
	if err != nil {
		if drive.IsOAuthError(err) {
			return "", 0, newServiceErrorMsg(utils.ErrForbidden, "Conecte o renueve su Google Drive")
		}
		return "", 0, ErrDriveUnavailable
	}
	mime := drive.DetectMimeType("", contentType, data)
	if !strings.HasPrefix(strings.ToLower(mime), "image/") {
		return "", 0, newServiceErrorMsg(utils.ErrUnsupportedMediaType, "Solo se permiten imágenes en las tarjetas")
	}
	if len(data) > maxStudyPublicSnapshotBytes {
		return "", 0, newServiceError(utils.ErrFileTooLarge)
	}
	return "data:" + mime + ";base64," + base64.StdEncoding.EncodeToString(data), len(data), nil
}
