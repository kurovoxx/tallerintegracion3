package service

import (
	"context"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/model"
)

type taskPermissionReader interface {
	GetMemberRole(ctx context.Context, groupID, userID pgtype.UUID) (string, error)
	GetMemberPermissions(ctx context.Context, groupID, userID pgtype.UUID) (model.MemberPermissions, error)
}

// RN-PROD-02: Sprint y Kanban comparten la política de escritura.
// El repositorio combina el permiso global con las excepciones individuales.
func requireTaskEditor(ctx context.Context, repo taskPermissionReader, gid, uid pgtype.UUID) error {
	role, err := repo.GetMemberRole(ctx, gid, uid)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrForbidden
		}
		return err
	}
	if role == model.RoleAdmin {
		return nil
	}
	perms, err := repo.GetMemberPermissions(ctx, gid, uid)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrForbidden
		}
		return err
	}
	if !perms.CanEditKanban {
		return ErrForbidden
	}
	return nil
}
