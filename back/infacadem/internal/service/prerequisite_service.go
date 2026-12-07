package service

import (
	"context"
	"errors"
	"strings"

	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/utils"
)

// PrerequisiteStore es el contrato que el service espera del repository.
type PrerequisiteStore interface {
	SubjectCurriculum(ctx context.Context, subjectID, userID string) (string, bool, error)
	Create(ctx context.Context, subjectID, requiredSubjectID string) (*model.Prerequisite, error)
	ListBySubject(ctx context.Context, subjectID, userID string) ([]model.Prerequisite, bool, error)
	ListByCurriculum(ctx context.Context, curriculumID, userID string) ([]model.Prerequisite, bool, error)
	Delete(ctx context.Context, id, userID string) (bool, error)
}

// PrerequisiteService contiene las reglas de subject_prerequisites.
type PrerequisiteService struct {
	repo PrerequisiteStore
}

func NewPrerequisiteService(repo PrerequisiteStore) *PrerequisiteService {
	return &PrerequisiteService{repo: repo}
}

// Create declara que subjectID requiere aprobar requiredSubjectID.
//   - subjectID ajeno o inexistente → 404.
//   - requerido ajeno, de otra malla, o el mismo ramo → 400.
//   - par repetido → 409.
//   - si cerraría un ciclo (A→B→…→A) → 400.
func (s *PrerequisiteService) Create(ctx context.Context, userID, subjectID, requiredSubjectID string) (*model.Prerequisite, error) {
	if err := requireUser(userID); err != nil {
		return nil, err
	}
	subjectID, err := ValidateUUID(subjectID)
	if err != nil {
		return nil, err
	}
	requiredSubjectID, err = ValidateUUID(requiredSubjectID)
	if err != nil {
		return nil, err
	}
	uid := strings.TrimSpace(userID)

	curriculumID, ok, err := s.repo.SubjectCurriculum(ctx, subjectID, uid)
	if err != nil {
		return nil, err
	}
	if !ok {
		return nil, NewServiceError(utils.ErrNotFound)
	}
	if subjectID == requiredSubjectID {
		return nil, NewServiceError(utils.ErrInvalidPrerequisite)
	}
	requiredCurriculum, ok, err := s.repo.SubjectCurriculum(ctx, requiredSubjectID, uid)
	if err != nil {
		return nil, err
	}
	if !ok || requiredCurriculum != curriculumID {
		return nil, NewServiceError(utils.ErrInvalidPrerequisite)
	}

	edges, _, err := s.repo.ListByCurriculum(ctx, curriculumID, uid)
	if err != nil {
		return nil, err
	}
	if wouldCreateCycle(edges, subjectID, requiredSubjectID) {
		return nil, NewServiceError(utils.ErrInvalidPrerequisite)
	}

	out, err := s.repo.Create(ctx, subjectID, requiredSubjectID)
	if err != nil {
		if errors.Is(err, repository.ErrPrerequisiteExists) {
			return nil, NewServiceError(utils.ErrConflict)
		}
		return nil, err
	}
	return out, nil
}

// wouldCreateCycle reporta si agregar "subjectID requiere requiredID"
// cerraría un ciclo: ocurre si, siguiendo los requisitos de requiredID,
// se llega a subjectID.
func wouldCreateCycle(edges []model.Prerequisite, subjectID, requiredID string) bool {
	requires := make(map[string][]string)
	for _, e := range edges {
		requires[e.SubjectID] = append(requires[e.SubjectID], e.RequiredSubjectID)
	}
	seen := map[string]bool{}
	stack := []string{requiredID}
	for len(stack) > 0 {
		cur := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		if cur == subjectID {
			return true
		}
		if seen[cur] {
			continue
		}
		seen[cur] = true
		stack = append(stack, requires[cur]...)
	}
	return false
}

// ListBySubject lista los requisitos de una materia propia; 404 si es ajena.
func (s *PrerequisiteService) ListBySubject(ctx context.Context, userID, subjectID string) ([]model.Prerequisite, error) {
	if err := requireUser(userID); err != nil {
		return nil, err
	}
	subjectID, err := ValidateUUID(subjectID)
	if err != nil {
		return nil, err
	}
	out, owned, err := s.repo.ListBySubject(ctx, subjectID, strings.TrimSpace(userID))
	if err != nil {
		return nil, err
	}
	if !owned {
		return nil, NewServiceError(utils.ErrNotFound)
	}
	if out == nil {
		out = []model.Prerequisite{}
	}
	return out, nil
}

// ListByCurriculum lista todos los vínculos de una malla propia; 404 si es ajena.
func (s *PrerequisiteService) ListByCurriculum(ctx context.Context, userID, curriculumID string) ([]model.Prerequisite, error) {
	if err := requireUser(userID); err != nil {
		return nil, err
	}
	curriculumID, err := ValidateUUID(curriculumID)
	if err != nil {
		return nil, err
	}
	out, owned, err := s.repo.ListByCurriculum(ctx, curriculumID, strings.TrimSpace(userID))
	if err != nil {
		return nil, err
	}
	if !owned {
		return nil, NewServiceError(utils.ErrNotFound)
	}
	if out == nil {
		out = []model.Prerequisite{}
	}
	return out, nil
}

// Delete borra un vínculo propio; 404 si no existe o es ajeno.
func (s *PrerequisiteService) Delete(ctx context.Context, userID, id string) error {
	if err := requireUser(userID); err != nil {
		return err
	}
	id, err := ValidateUUID(id)
	if err != nil {
		return err
	}
	deleted, err := s.repo.Delete(ctx, id, strings.TrimSpace(userID))
	if err != nil {
		return err
	}
	if !deleted {
		return NewServiceError(utils.ErrNotFound)
	}
	return nil
}
