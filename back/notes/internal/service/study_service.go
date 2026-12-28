package service

import (
	"context"
	"errors"
	"math"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/drive"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

const (
	studyMaxNameRunes        = 120
	studyMaxCardRunes        = 20000
	studyMaxCardsPerSet      = 500
	studyMaxHotspotsPerCard  = 60
	studyMaxHotspotTextRunes = 2000
	studyMaxHotspotIDRunes   = 64
)

// studyStore abstrae el repositorio de la Zona de estudio para permitir mocks
// en pruebas de servicio sin acoplar la lógica al pool pgx.
type studyStore interface {
	VerifySchema(ctx context.Context) error
	EnsureDefaultTimers(ctx context.Context, userID string) error
	ListTimers(ctx context.Context, userID string) ([]model.StudyTimer, error)
	CreateTimer(ctx context.Context, userID, name string, focus, brk int) (*model.StudyTimer, error)
	UpdateTimer(ctx context.Context, userID, id, name string, focus, brk int) (*model.StudyTimer, error)
	DeleteTimer(ctx context.Context, userID, id string) error
	ListSets(ctx context.Context, userID, subjectID, query string) ([]model.StudySet, error)
	GetSet(ctx context.Context, userID, id string) (*model.StudySet, error)
	CreateSet(ctx context.Context, userID, name string, subjectID *string, cards []model.StudyCardInput) (*model.StudySet, error)
	UpdateSet(ctx context.Context, userID, setID, name string, subjectID *string, cards []model.StudyCardInput) (*model.StudySet, error)
	DeleteSet(ctx context.Context, userID, setID string) error
	ListQueue(ctx context.Context, userID, setID string, limit int) ([]model.StudyCard, error)
	GetCardForUser(ctx context.Context, userID, cardID string) (*model.StudyCard, error)
	ApplyReview(ctx context.Context, userID, cardID string, c *model.StudyCard) (*model.StudyCard, error)
	CreateSession(ctx context.Context, userID string, s model.StudySession) (*model.StudySession, error)
	ListSessions(ctx context.Context, userID string, since time.Time) ([]model.StudySession, error)
}

type StudyService struct {
	repo            studyStore
	drive           drive.Client
	publicSnapshots StudyPublicSnapshotStore
	publicViewerURL string
}

func NewStudyService(repo studyStore, driveClient drive.Client) *StudyService {
	return &StudyService{repo: repo, drive: driveClient}
}

func (s *StudyService) VerifySchema(ctx context.Context) error {
	return s.repo.VerifySchema(ctx)
}

func studyRepoError(err error) error {
	switch {
	case err == nil:
		return nil
	case errors.Is(err, repository.ErrStudyNotFound), errors.Is(err, repository.ErrStudyCardNotFound):
		return newServiceErrorMsg(utils.ErrNotFound, "Recurso de estudio no encontrado")
	case errors.Is(err, repository.ErrStudyInvalidCard):
		return newServiceErrorMsg(utils.ErrBadRequest, "Cada tarjeta debe tener texto o una imagen")
	case errors.Is(err, repository.ErrStudyConflict):
		return newServiceErrorMsg(utils.ErrConflict, "Ya existe un temporizador con ese nombre")
	default:
		return ErrInternalDatabase
	}
}

func validateStudyName(name string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" || utf8.RuneCountInString(name) > studyMaxNameRunes {
		return "", newServiceErrorMsg(utils.ErrBadRequest, "El nombre es obligatorio (máximo 120 caracteres)")
	}
	return name, nil
}

func validateStudySubjectID(subjectID *string) (*string, error) {
	if subjectID == nil {
		return nil, nil
	}
	v := strings.TrimSpace(*subjectID)
	if v == "" {
		return nil, nil
	}
	if !utils.ValidateUUID(v) {
		return nil, newServiceError(utils.ErrInvalidSubjectID)
	}
	return &v, nil
}

func validateStudyTimer(name string, focus, brk int) (string, error) {
	name, err := validateStudyName(name)
	if err != nil {
		return "", err
	}
	if focus < 1 || focus > 720 {
		return "", newServiceErrorMsg(utils.ErrBadRequest, "El foco debe estar entre 1 y 720 minutos")
	}
	if brk < 0 || brk > 180 {
		return "", newServiceErrorMsg(utils.ErrBadRequest, "El descanso debe estar entre 0 y 180 minutos")
	}
	return name, nil
}

func validateStudyCardType(raw string) (string, error) {
	cardType := strings.ToLower(strings.TrimSpace(raw))
	if cardType == "" {
		cardType = model.StudyCardTypeStandard
	}
	if cardType != model.StudyCardTypeStandard && cardType != model.StudyCardTypeDiagram {
		return "", newServiceErrorMsg(utils.ErrBadRequest, "Tipo de tarjeta inválido")
	}
	return cardType, nil
}

// validateDiagramHotspots normaliza las zonas interactivas de una tarjeta
// diagrama: IDs únicos (generándolos si faltan), coordenadas normalizadas
// finitas dentro de 0..1 y textos Markdown acotados.
func validateDiagramHotspots(hotspots []model.DiagramHotspot) ([]model.DiagramHotspot, error) {
	if len(hotspots) == 0 {
		return nil, newServiceErrorMsg(utils.ErrBadRequest, "Una tarjeta diagrama necesita al menos una zona interactiva")
	}
	if len(hotspots) > studyMaxHotspotsPerCard {
		return nil, newServiceErrorMsg(utils.ErrBadRequest, "Una tarjeta diagrama tiene demasiadas zonas interactivas")
	}
	out := make([]model.DiagramHotspot, len(hotspots))
	seen := make(map[string]bool, len(hotspots))
	for i, h := range hotspots {
		id := strings.TrimSpace(h.ID)
		if id == "" {
			id = uuid.NewString()
		}
		if utf8.RuneCountInString(id) > studyMaxHotspotIDRunes {
			return nil, newServiceErrorMsg(utils.ErrBadRequest, "ID de zona interactiva inválido")
		}
		if seen[id] {
			return nil, newServiceErrorMsg(utils.ErrBadRequest, "Hay zonas interactivas repetidas")
		}
		seen[id] = true
		if math.IsNaN(h.X) || math.IsInf(h.X, 0) || h.X < 0 || h.X > 1 ||
			math.IsNaN(h.Y) || math.IsInf(h.Y, 0) || h.Y < 0 || h.Y > 1 {
			return nil, newServiceErrorMsg(utils.ErrBadRequest, "La posición de una zona interactiva es inválida")
		}
		if math.IsNaN(h.DX) || math.IsInf(h.DX, 0) || h.DX < -1 || h.DX > 1 ||
			math.IsNaN(h.DY) || math.IsInf(h.DY, 0) || h.DY < -1 || h.DY > 1 {
			return nil, newServiceErrorMsg(utils.ErrBadRequest, "El desplazamiento de una zona interactiva es inválido")
		}
		text := strings.TrimSpace(h.Text)
		if text == "" {
			return nil, newServiceErrorMsg(utils.ErrBadRequest, "Cada zona interactiva debe tener texto")
		}
		if utf8.RuneCountInString(text) > studyMaxHotspotTextRunes {
			return nil, newServiceErrorMsg(utils.ErrBadRequest, "El texto de una zona interactiva es demasiado largo")
		}
		out[i] = model.DiagramHotspot{
			ID:   id,
			X:    h.X,
			Y:    h.Y,
			DX:   h.DX,
			DY:   h.DY,
			Text: text,
		}
	}
	return out, nil
}

func validateStudyCards(cards []model.StudyCardInput) ([]model.StudyCardInput, error) {
	if len(cards) > studyMaxCardsPerSet {
		return nil, newServiceErrorMsg(utils.ErrBadRequest, "Un set no puede tener más de 500 tarjetas")
	}
	out := make([]model.StudyCardInput, len(cards))
	for i, c := range cards {
		if c.ID != nil {
			id := strings.TrimSpace(*c.ID)
			if id == "" {
				c.ID = nil
			} else {
				if !utils.ValidateUUID(id) {
					return nil, newServiceErrorMsg(utils.ErrBadRequest, "ID de tarjeta inválido")
				}
				c.ID = &id
			}
		}
		cardType, err := validateStudyCardType(c.CardType)
		if err != nil {
			return nil, err
		}
		c.CardType = cardType
		if utf8.RuneCountInString(c.FrontContent) > studyMaxCardRunes ||
			utf8.RuneCountInString(c.BackContent) > studyMaxCardRunes {
			return nil, newServiceErrorMsg(utils.ErrBadRequest, "El contenido de una tarjeta es demasiado largo")
		}
		c.FrontImageFileID = trimStringPtr(c.FrontImageFileID)
		c.FrontImageURL = trimStringPtr(c.FrontImageURL)
		c.BackImageFileID = trimStringPtr(c.BackImageFileID)
		c.BackImageURL = trimStringPtr(c.BackImageURL)
		if c.FrontImageFileID == nil {
			c.FrontImageURL = nil
		}
		if c.BackImageFileID == nil {
			c.BackImageURL = nil
		}
		if cardType == model.StudyCardTypeDiagram {
			if c.FrontImageFileID == nil {
				return nil, newServiceErrorMsg(utils.ErrBadRequest, "Una tarjeta diagrama necesita una imagen")
			}
			hotspots, err := validateDiagramHotspots(c.Hotspots)
			if err != nil {
				return nil, err
			}
			c.Hotspots = hotspots
			// Una tarjeta diagrama se estudia solo con la imagen y sus zonas:
			// el texto suelto de anverso/reverso no se usa.
			c.FrontContent = ""
			c.BackContent = ""
			c.BackImageFileID = nil
			c.BackImageURL = nil
		} else {
			c.Hotspots = nil
		}
		hasContent := strings.TrimSpace(c.FrontContent) != "" ||
			strings.TrimSpace(c.BackContent) != "" ||
			c.FrontImageFileID != nil || c.BackImageFileID != nil
		if !hasContent {
			return nil, newServiceErrorMsg(utils.ErrBadRequest, "Cada tarjeta debe tener texto o una imagen")
		}
		out[i] = c
	}
	return out, nil
}

func trimStringPtr(p *string) *string {
	if p == nil {
		return nil
	}
	v := strings.TrimSpace(*p)
	if v == "" {
		return nil
	}
	return &v
}

// ------------------------------- Timers -------------------------------

func (s *StudyService) ListTimers(ctx context.Context, userID string) ([]model.StudyTimer, error) {
	if err := s.repo.EnsureDefaultTimers(ctx, userID); err != nil {
		return nil, studyRepoError(err)
	}
	timers, err := s.repo.ListTimers(ctx, userID)
	if err != nil {
		return nil, studyRepoError(err)
	}
	return timers, nil
}

func (s *StudyService) CreateTimer(ctx context.Context, userID, name string, focus, brk int) (*model.StudyTimer, error) {
	name, err := validateStudyTimer(name, focus, brk)
	if err != nil {
		return nil, err
	}
	t, err := s.repo.CreateTimer(ctx, userID, name, focus, brk)
	if err != nil {
		return nil, studyRepoError(err)
	}
	return t, nil
}

func (s *StudyService) UpdateTimer(ctx context.Context, userID, id, name string, focus, brk int) (*model.StudyTimer, error) {
	if !utils.ValidateUUID(id) {
		return nil, newServiceErrorMsg(utils.ErrNotFound, "Temporizador no encontrado")
	}
	name, err := validateStudyTimer(name, focus, brk)
	if err != nil {
		return nil, err
	}
	t, err := s.repo.UpdateTimer(ctx, userID, id, name, focus, brk)
	if err != nil {
		return nil, studyRepoError(err)
	}
	return t, nil
}

func (s *StudyService) DeleteTimer(ctx context.Context, userID, id string) error {
	if !utils.ValidateUUID(id) {
		return newServiceErrorMsg(utils.ErrNotFound, "Temporizador no encontrado")
	}
	return studyRepoError(s.repo.DeleteTimer(ctx, userID, id))
}

// ------------------------------- Sets -------------------------------

func (s *StudyService) ListSets(ctx context.Context, userID, subjectID, query string) ([]model.StudySet, error) {
	subject := strings.TrimSpace(subjectID)
	if subject != "" && !utils.ValidateUUID(subject) {
		return nil, newServiceError(utils.ErrInvalidSubjectID)
	}
	sets, err := s.repo.ListSets(ctx, userID, subject, strings.TrimSpace(query))
	if err != nil {
		return nil, studyRepoError(err)
	}
	return sets, nil
}

func (s *StudyService) GetSet(ctx context.Context, userID, id string) (*model.StudySet, error) {
	if !utils.ValidateUUID(id) {
		return nil, newServiceErrorMsg(utils.ErrNotFound, "Set de flashcards no encontrado")
	}
	set, err := s.repo.GetSet(ctx, userID, id)
	if err != nil {
		return nil, studyRepoError(err)
	}
	return set, nil
}

func (s *StudyService) CreateSet(ctx context.Context, userID, name string, subjectID *string, cards []model.StudyCardInput) (*model.StudySet, error) {
	name, err := validateStudyName(name)
	if err != nil {
		return nil, err
	}
	subject, err := validateStudySubjectID(subjectID)
	if err != nil {
		return nil, err
	}
	validated, err := validateStudyCards(cards)
	if err != nil {
		return nil, err
	}
	set, err := s.repo.CreateSet(ctx, userID, name, subject, validated)
	if err != nil {
		return nil, studyRepoError(err)
	}
	return set, nil
}

func (s *StudyService) UpdateSet(ctx context.Context, userID, id, name string, subjectID *string, cards []model.StudyCardInput) (*model.StudySet, error) {
	if !utils.ValidateUUID(id) {
		return nil, newServiceErrorMsg(utils.ErrNotFound, "Set de flashcards no encontrado")
	}
	name, err := validateStudyName(name)
	if err != nil {
		return nil, err
	}
	subject, err := validateStudySubjectID(subjectID)
	if err != nil {
		return nil, err
	}
	validated, err := validateStudyCards(cards)
	if err != nil {
		return nil, err
	}
	set, err := s.repo.UpdateSet(ctx, userID, id, name, subject, validated)
	if err != nil {
		return nil, studyRepoError(err)
	}
	return set, nil
}

func (s *StudyService) DeleteSet(ctx context.Context, userID, id string) error {
	if !utils.ValidateUUID(id) {
		return newServiceErrorMsg(utils.ErrNotFound, "Set de flashcards no encontrado")
	}
	return studyRepoError(s.repo.DeleteSet(ctx, userID, id))
}

func (s *StudyService) ListQueue(ctx context.Context, userID, setID string, limit int) ([]model.StudyCard, error) {
	if !utils.ValidateUUID(setID) {
		return nil, newServiceErrorMsg(utils.ErrNotFound, "Set de flashcards no encontrado")
	}
	cards, err := s.repo.ListQueue(ctx, userID, setID, limit)
	if err != nil {
		return nil, studyRepoError(err)
	}
	return cards, nil
}

// ------------------------------- SRS -------------------------------

// NextReview aplica un algoritmo tipo Anki a una tarjeta y devuelve sus nuevos
// campos SRS. rating: again | hard | good | easy.
func NextReview(card model.StudyCard, rating string, now time.Time) (model.StudyCard, error) {
	rating = strings.ToLower(strings.TrimSpace(rating))
	switch rating {
	case "otra_vez", "otra vez", "dificil", "difícil":
		if rating == "dificil" || rating == "difícil" {
			rating = "hard"
		} else {
			rating = "again"
		}
	case "bien":
		rating = "good"
	case "facil", "fácil":
		rating = "easy"
	}
	ease := card.EaseFactor
	if ease < 1.3 || ease > 4.0 {
		ease = 2.5
	}
	state := card.State
	if state == "" {
		state = "new"
	}
	interval := card.IntervalDays
	if interval < 0 {
		interval = 0
	}
	minute := time.Minute
	next := card
	next.LastReviewedAt = &now

	switch rating {
	case "again":
		if state == "review" {
			next.Lapses = card.Lapses + 1
			next.EaseFactor = math.Max(1.3, ease-0.2)
			next.State = "relearning"
		} else {
			next.EaseFactor = ease
			next.State = "learning"
			if state == "relearning" {
				next.State = "relearning"
			}
		}
		next.IntervalDays = 0
		next.DueAt = now.Add(minute)
		next.Repetitions = 0
	case "hard":
		if state == "review" {
			next.EaseFactor = math.Max(1.3, ease-0.15)
			next.IntervalDays = roundInterval(math.Max(1, interval*1.2))
			next.DueAt = now.Add(daysDuration(next.IntervalDays))
			next.Repetitions = card.Repetitions + 1
			next.State = "review"
		} else {
			next.EaseFactor = ease
			next.State = "learning"
			if state == "relearning" {
				next.State = "relearning"
			}
			next.IntervalDays = 0
			next.DueAt = now.Add(6 * minute)
			next.Repetitions = card.Repetitions
		}
	case "good":
		next.EaseFactor = ease
		if state == "review" {
			next.IntervalDays = roundInterval(math.Max(1, interval*ease))
		} else {
			next.IntervalDays = 1
		}
		next.DueAt = now.Add(daysDuration(next.IntervalDays))
		next.Repetitions = card.Repetitions + 1
		next.State = "review"
	case "easy":
		if state == "review" {
			next.EaseFactor = math.Min(4.0, ease+0.15)
			next.IntervalDays = roundInterval(math.Max(1, interval*ease*1.3))
		} else {
			next.EaseFactor = ease
			next.IntervalDays = 4
		}
		next.DueAt = now.Add(daysDuration(next.IntervalDays))
		next.Repetitions = card.Repetitions + 1
		next.State = "review"
	default:
		return card, newServiceErrorMsg(utils.ErrBadRequest, "Calificación inválida")
	}
	return next, nil
}

func roundInterval(v float64) float64 {
	return math.Round(v*10) / 10
}

func daysDuration(days float64) time.Duration {
	return time.Duration(days * 24 * float64(time.Hour))
}

func (s *StudyService) ReviewCard(ctx context.Context, userID, cardID, rating string) (*model.StudyCard, error) {
	if !utils.ValidateUUID(cardID) {
		return nil, newServiceErrorMsg(utils.ErrNotFound, "Tarjeta no encontrada")
	}
	card, err := s.repo.GetCardForUser(ctx, userID, cardID)
	if err != nil {
		return nil, studyRepoError(err)
	}
	next, err := NextReview(*card, rating, time.Now().UTC())
	if err != nil {
		return nil, err
	}
	updated, err := s.repo.ApplyReview(ctx, userID, cardID, &next)
	if err != nil {
		return nil, studyRepoError(err)
	}
	return updated, nil
}

// GetCardImage descarga la imagen (anverso o reverso) desde el Drive del dueño.
func (s *StudyService) GetCardImage(ctx context.Context, userID, cardID, side string) ([]byte, string, error) {
	if !utils.ValidateUUID(cardID) {
		return nil, "", newServiceErrorMsg(utils.ErrNotFound, "Tarjeta no encontrada")
	}
	side = strings.ToLower(strings.TrimSpace(side))
	if side != "front" && side != "back" {
		return nil, "", newServiceErrorMsg(utils.ErrBadRequest, "Lado inválido")
	}
	card, err := s.repo.GetCardForUser(ctx, userID, cardID)
	if err != nil {
		return nil, "", studyRepoError(err)
	}
	var fileID *string
	if side == "front" {
		fileID = card.FrontImageFileID
	} else {
		fileID = card.BackImageFileID
	}
	if fileID == nil || strings.TrimSpace(*fileID) == "" {
		return nil, "", newServiceErrorMsg(utils.ErrNotFound, "La tarjeta no tiene imagen en ese lado")
	}
	if s.drive == nil {
		return nil, "", ErrDriveUnavailable
	}
	driveCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	data, contentType, err := s.drive.DownloadAttachment(driveCtx, userID, *fileID)
	if err != nil {
		if drive.IsOAuthError(err) {
			return nil, "", newServiceErrorMsg(utils.ErrForbidden, "Conecte o renueve su Google Drive")
		}
		return nil, "", ErrDriveUnavailable
	}
	mime := drive.DetectMimeType("", contentType, data)
	if !strings.HasPrefix(strings.ToLower(mime), "image/") {
		return nil, "", newServiceErrorMsg(utils.ErrUnsupportedMediaType, "Solo se permiten imágenes en las tarjetas")
	}
	return data, mime, nil
}

// ------------------------------- Sessions -------------------------------

func validateStudySession(s model.StudySession) (model.StudySession, error) {
	s.TimerName = strings.TrimSpace(s.TimerName)
	if s.TimerName == "" {
		s.TimerName = "Sesión de estudio"
	}
	if utf8.RuneCountInString(s.TimerName) > studyMaxNameRunes {
		s.TimerName = string([]rune(s.TimerName)[:studyMaxNameRunes])
	}
	if s.FocusMinutes < 1 || s.FocusMinutes > 720 {
		return s, newServiceErrorMsg(utils.ErrBadRequest, "El foco debe estar entre 1 y 720 minutos")
	}
	if s.BreakMinutes < 0 || s.BreakMinutes > 180 {
		return s, newServiceErrorMsg(utils.ErrBadRequest, "El descanso debe estar entre 0 y 180 minutos")
	}
	if s.CompletedFocusSeconds < 0 || s.CompletedBreaks < 0 {
		return s, newServiceErrorMsg(utils.ErrBadRequest, "Los contadores no pueden ser negativos")
	}
	subject, err := validateStudySubjectID(s.SubjectID)
	if err != nil {
		return s, err
	}
	s.SubjectID = subject
	if s.Status == "" {
		s.Status = "completed"
	}
	if s.Status != "completed" && s.Status != "abandoned" {
		return s, newServiceErrorMsg(utils.ErrBadRequest, "Estado de sesión inválido")
	}
	now := time.Now().UTC()
	if s.StartedAt.IsZero() {
		s.StartedAt = now
	}
	if s.EndedAt == nil {
		s.EndedAt = &now
	}
	if s.EndedAt.Before(s.StartedAt) {
		return s, newServiceErrorMsg(utils.ErrBadRequest, "La sesión termina antes de empezar")
	}
	return s, nil
}

func (s *StudyService) CreateSession(ctx context.Context, userID string, session model.StudySession) (*model.StudySession, error) {
	validated, err := validateStudySession(session)
	if err != nil {
		return nil, err
	}
	out, err := s.repo.CreateSession(ctx, userID, validated)
	if err != nil {
		return nil, studyRepoError(err)
	}
	return out, nil
}

func (s *StudyService) ListSessions(ctx context.Context, userID string, days int) ([]model.StudySession, error) {
	if days <= 0 {
		days = 7
	}
	if days > 90 {
		days = 90
	}
	since := time.Now().UTC().AddDate(0, 0, -days+1).Truncate(24 * time.Hour)
	sessions, err := s.repo.ListSessions(ctx, userID, since)
	if err != nil {
		return nil, studyRepoError(err)
	}
	return sessions, nil
}
