package service

import (
	"context"
	"errors"
	"strings"

	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/utils"
)

// AdminStore es lo que el panel necesita del repositorio (fakes en tests).
type AdminStore interface {
	Overview(ctx context.Context) (*model.AdminOverview, error)
	ListUsers(ctx context.Context, f repository.AdminUserFilter) ([]model.AdminUser, int, error)
	GetUser(ctx context.Context, id string) (*model.AdminUser, error)
	UpdateUser(ctx context.Context, id string, role, status *string) (*model.AdminUser, error)
	ListPublicNotes(ctx context.Context, q string, limit int) ([]model.AdminPublicNote, error)
	ListGroups(ctx context.Context, q string, limit int) ([]model.AdminGroup, error)
}

const (
	adminDefaultLimit  = 25
	adminMaxLimit      = 100
	adminResourceLimit = 50
)

// AdminService aplica las reglas del panel de administración de plataforma.
type AdminService struct {
	store AdminStore
}

func NewAdminService(store AdminStore) *AdminService {
	return &AdminService{store: store}
}

func (s *AdminService) Overview(ctx context.Context) (*model.AdminOverview, error) {
	return s.store.Overview(ctx)
}

// ListUsers pagina usuarios (limit 1..100, por defecto 25) con filtros
// opcionales de texto, rol y estado.
func (s *AdminService) ListUsers(ctx context.Context, f repository.AdminUserFilter) (*model.AdminUsersPage, error) {
	f.Role = strings.TrimSpace(f.Role)
	f.Status = strings.TrimSpace(f.Status)
	if f.Role != "" && !validPlatformRole(f.Role) || f.Status != "" && !validUserStatus(f.Status) {
		return nil, NewServiceError(utils.ErrInvalidAdminUpdate)
	}
	if f.Limit <= 0 {
		f.Limit = adminDefaultLimit
	}
	if f.Limit > adminMaxLimit {
		f.Limit = adminMaxLimit
	}
	if f.Offset < 0 {
		f.Offset = 0
	}
	items, total, err := s.store.ListUsers(ctx, f)
	if err != nil {
		return nil, err
	}
	return &model.AdminUsersPage{Items: items, Total: total, Limit: f.Limit, Offset: f.Offset}, nil
}

// UpdateUser cambia rol y/o estado de otro usuario. Reglas:
//   - al menos un campo y valores válidos;
//   - nadie se cambia a sí mismo (evita quedarse sin administradores);
//   - no se suspende a un admin: primero se le quita el rol.
func (s *AdminService) UpdateUser(ctx context.Context, actorID, targetID string, role, status *string) (*model.AdminUser, error) {
	role = trimmedOrNil(role)
	status = trimmedOrNil(status)
	if role == nil && status == nil {
		return nil, NewServiceError(utils.ErrInvalidAdminUpdate)
	}
	if role != nil && !validPlatformRole(*role) || status != nil && !validUserStatus(*status) {
		return nil, NewServiceError(utils.ErrInvalidAdminUpdate)
	}
	if actorID == targetID {
		return nil, NewServiceError(utils.ErrAdminSelfChange)
	}
	current, err := s.store.GetUser(ctx, targetID)
	if errors.Is(err, repository.ErrAdminUserNotFound) {
		return nil, NewServiceError(utils.ErrUserNotFound)
	}
	if err != nil {
		return nil, err
	}
	finalRole := current.PlatformRole
	if role != nil {
		finalRole = *role
	}
	finalStatus := current.Status
	if status != nil {
		finalStatus = *status
	}
	if finalRole == model.PlatformRoleAdmin && finalStatus == model.UserStatusSuspended {
		return nil, NewServiceError(utils.ErrCannotSuspendAdmin)
	}
	updated, err := s.store.UpdateUser(ctx, targetID, role, status)
	if errors.Is(err, repository.ErrAdminUserNotFound) {
		return nil, NewServiceError(utils.ErrUserNotFound)
	}
	return updated, err
}

func (s *AdminService) ListPublicNotes(ctx context.Context, q string) ([]model.AdminPublicNote, error) {
	return s.store.ListPublicNotes(ctx, q, adminResourceLimit)
}

func (s *AdminService) ListGroups(ctx context.Context, q string) ([]model.AdminGroup, error) {
	return s.store.ListGroups(ctx, q, adminResourceLimit)
}

func validPlatformRole(r string) bool {
	return r == model.PlatformRoleUser || r == model.PlatformRoleAdmin
}

func validUserStatus(s string) bool {
	return s == model.UserStatusActive || s == model.UserStatusSuspended
}

func trimmedOrNil(v *string) *string {
	if v == nil {
		return nil
	}
	t := strings.TrimSpace(*v)
	if t == "" {
		return nil
	}
	return &t
}
