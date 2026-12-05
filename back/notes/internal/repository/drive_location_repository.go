package repository

import (
	"context"
	"errors"
	"fmt"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

// DriveLocationRepository gestiona notes.drive_file_locations para rastrear
// qué cuenta Google Drive posee el archivo actual (y archivos previos) de cada
// nota y adjunto.
type DriveLocationRepository struct {
	pool *pgxpool.Pool
}

func NewDriveLocationRepository(pool *pgxpool.Pool) *DriveLocationRepository {
	return &DriveLocationRepository{pool: pool}
}

func normalizeDriveAccountEmail(email string) string {
	return strings.ToLower(strings.TrimSpace(email))
}

// EnsureSchema crea notes.drive_file_locations si la base aún no ejecutó la
// migración 007 (p. ej. volumen Docker previo). Idempotente.
func (r *DriveLocationRepository) EnsureSchema(ctx context.Context) error {
	if r.pool == nil {
		return nil
	}
	_, err := r.pool.Exec(ctx, `
		CREATE TABLE IF NOT EXISTS notes.drive_file_locations (
			owner_user_id uuid NOT NULL,
			entity_type varchar(20) NOT NULL CHECK (entity_type IN ('note', 'attachment')),
			entity_id uuid NOT NULL,
			drive_account_email varchar(255) NOT NULL,
			external_file_id varchar(255) NOT NULL,
			file_url varchar(500),
			is_current boolean NOT NULL DEFAULT false,
			updated_at timestamptz NOT NULL DEFAULT now(),
			PRIMARY KEY (entity_type, entity_id, drive_account_email)
		);
		CREATE INDEX IF NOT EXISTS idx_drive_file_locations_owner_current
			ON notes.drive_file_locations (owner_user_id, is_current)
			WHERE is_current = true;
		CREATE UNIQUE INDEX IF NOT EXISTS idx_drive_file_locations_entity_current
			ON notes.drive_file_locations (entity_type, entity_id)
			WHERE is_current = true;
	`)
	return err
}

// SetCurrent marca en una sola transacción el archivo activo para una entidad
// (nota o adjunto) en una cuenta Drive concreta, preservando las ubicaciones
// previas de otras cuentas como is_current = false para retornos A -> B -> C -> A.
func (r *DriveLocationRepository) SetCurrent(ctx context.Context, ownerUserID, entityType, entityID, driveAccountEmail, externalFileID string, fileURL *string) error {
	email := normalizeDriveAccountEmail(driveAccountEmail)
	if r.pool == nil || email == "" || strings.TrimSpace(externalFileID) == "" {
		return nil
	}
	tx, err := r.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("begin set current drive location: %w", err)
	}
	defer tx.Rollback(context.Background())

	if _, err := tx.Exec(ctx, `
		UPDATE notes.drive_file_locations
		   SET is_current = false, updated_at = now()
		 WHERE entity_type = $1 AND entity_id = $2::uuid AND is_current = true AND drive_account_email <> $3`,
		entityType, entityID, email,
	); err != nil {
		return fmt.Errorf("clear current drive location: %w", err)
	}

	if _, err := tx.Exec(ctx, `
		INSERT INTO notes.drive_file_locations (
			owner_user_id, entity_type, entity_id, drive_account_email, external_file_id, file_url, is_current, updated_at
		) VALUES ($1::uuid, $2, $3::uuid, $4, $5, $6, true, now())
		ON CONFLICT (entity_type, entity_id, drive_account_email) DO UPDATE
		SET external_file_id = EXCLUDED.external_file_id,
		    file_url = COALESCE(EXCLUDED.file_url, notes.drive_file_locations.file_url),
		    is_current = true,
		    updated_at = now()`,
		ownerUserID, entityType, entityID, email, strings.TrimSpace(externalFileID), fileURL,
	); err != nil {
		return fmt.Errorf("upsert drive location: %w", err)
	}

	if err := tx.Commit(ctx); err != nil {
		return fmt.Errorf("commit drive location: %w", err)
	}
	return nil
}

// GetByAccount devuelve la ubicación conocida de una entidad en una cuenta Drive.
func (r *DriveLocationRepository) GetByAccount(ctx context.Context, entityType, entityID, driveAccountEmail string) (*model.DriveFileLocation, error) {
	email := normalizeDriveAccountEmail(driveAccountEmail)
	if r.pool == nil || email == "" {
		return nil, nil
	}
	var loc model.DriveFileLocation
	err := r.pool.QueryRow(ctx, `
		SELECT owner_user_id, entity_type, entity_id, drive_account_email, external_file_id, file_url, is_current, updated_at
		  FROM notes.drive_file_locations
		 WHERE entity_type = $1 AND entity_id = $2::uuid AND drive_account_email = $3`,
		entityType, entityID, email,
	).Scan(&loc.OwnerUserID, &loc.EntityType, &loc.EntityID, &loc.DriveAccountEmail, &loc.ExternalFileID, &loc.FileURL, &loc.IsCurrent, &loc.UpdatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("get drive location by account: %w", err)
	}
	return &loc, nil
}

// GetCurrent devuelve la ubicación marcada como activa para una entidad.
func (r *DriveLocationRepository) GetCurrent(ctx context.Context, entityType, entityID string) (*model.DriveFileLocation, error) {
	if r.pool == nil {
		return nil, nil
	}
	var loc model.DriveFileLocation
	err := r.pool.QueryRow(ctx, `
		SELECT owner_user_id, entity_type, entity_id, drive_account_email, external_file_id, file_url, is_current, updated_at
		  FROM notes.drive_file_locations
		 WHERE entity_type = $1 AND entity_id = $2::uuid AND is_current = true
		 LIMIT 1`,
		entityType, entityID,
	).Scan(&loc.OwnerUserID, &loc.EntityType, &loc.EntityID, &loc.DriveAccountEmail, &loc.ExternalFileID, &loc.FileURL, &loc.IsCurrent, &loc.UpdatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("get current drive location: %w", err)
	}
	return &loc, nil
}

// ListCurrentByOwner devuelve las ubicaciones activas de todas las notas y
// adjuntos del usuario.
func (r *DriveLocationRepository) ListCurrentByOwner(ctx context.Context, ownerUserID string) ([]*model.DriveFileLocation, error) {
	if r.pool == nil {
		return nil, nil
	}
	rows, err := r.pool.Query(ctx, `
		SELECT owner_user_id, entity_type, entity_id, drive_account_email, external_file_id, file_url, is_current, updated_at
		  FROM notes.drive_file_locations
		 WHERE owner_user_id = $1::uuid AND is_current = true`,
		ownerUserID,
	)
	if err != nil {
		return nil, fmt.Errorf("list current drive locations: %w", err)
	}
	defer rows.Close()
	var out []*model.DriveFileLocation
	for rows.Next() {
		var loc model.DriveFileLocation
		if err := rows.Scan(&loc.OwnerUserID, &loc.EntityType, &loc.EntityID, &loc.DriveAccountEmail, &loc.ExternalFileID, &loc.FileURL, &loc.IsCurrent, &loc.UpdatedAt); err != nil {
			return nil, fmt.Errorf("scan current drive location: %w", err)
		}
		out = append(out, &loc)
	}
	return out, rows.Err()
}

// DeleteByEntity elimina el historial de ubicaciones cuando la nota o adjunto
// se borra definitivamente de Postgres.
func (r *DriveLocationRepository) DeleteByEntity(ctx context.Context, entityType, entityID string) error {
	if r.pool == nil {
		return nil
	}
	_, err := r.pool.Exec(ctx, `DELETE FROM notes.drive_file_locations WHERE entity_type = $1 AND entity_id = $2::uuid`, entityType, entityID)
	if err != nil {
		return fmt.Errorf("delete drive locations: %w", err)
	}
	return nil
}
