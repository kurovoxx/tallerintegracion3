package service

import (
	"context"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/repository"
)

// DriveAccountResolver resuelve el correo normalizado de la cuenta Google Drive
// conectada actualmente para un usuario.
type DriveAccountResolver interface {
	ConnectedDriveEmail(ctx context.Context, userID string) (string, error)
}

// AttachmentSyncStore es opcional sobre AttachmentStore: permite preasignar
// UUID al crear un adjunto (para etiquetarlo con notes_attachment_id en Drive)
// y actualizar su archivo Drive tras migrar entre cuentas.
type AttachmentSyncStore interface {
	CreateWithID(ctx context.Context, id, noteID, externalFileID, fileURL, fileType string, fileName *string, fileSize *int, isInline bool) (*model.Attachment, error)
	UpdateDriveFile(ctx context.Context, id, externalFileID, fileURL string) (*model.Attachment, error)
}

// DriveLocationStore rastrea en qué archivo de cada cuenta Google Drive vive
// cada nota y adjunto del usuario.
type DriveLocationStore interface {
	SetCurrent(ctx context.Context, ownerUserID, entityType, entityID, driveAccountEmail, externalFileID string, fileURL *string) error
	GetByAccount(ctx context.Context, entityType, entityID, driveAccountEmail string) (*model.DriveFileLocation, error)
	GetCurrent(ctx context.Context, entityType, entityID string) (*model.DriveFileLocation, error)
	ListCurrentByOwner(ctx context.Context, ownerUserID string) ([]*model.DriveFileLocation, error)
	DeleteByEntity(ctx context.Context, entityType, entityID string) error
}

type PGDriveLocationStore struct {
	repo *repository.DriveLocationRepository
}

func NewPGDriveLocationStore(pool *pgxpool.Pool) *PGDriveLocationStore {
	return &PGDriveLocationStore{repo: repository.NewDriveLocationRepository(pool)}
}

func (p *PGDriveLocationStore) EnsureSchema(ctx context.Context) error {
	return p.repo.EnsureSchema(ctx)
}

func (p *PGDriveLocationStore) SetCurrent(ctx context.Context, ownerUserID, entityType, entityID, driveAccountEmail, externalFileID string, fileURL *string) error {
	return p.repo.SetCurrent(ctx, ownerUserID, entityType, entityID, driveAccountEmail, externalFileID, fileURL)
}

func (p *PGDriveLocationStore) GetByAccount(ctx context.Context, entityType, entityID, driveAccountEmail string) (*model.DriveFileLocation, error) {
	return p.repo.GetByAccount(ctx, entityType, entityID, driveAccountEmail)
}

func (p *PGDriveLocationStore) GetCurrent(ctx context.Context, entityType, entityID string) (*model.DriveFileLocation, error) {
	return p.repo.GetCurrent(ctx, entityType, entityID)
}

func (p *PGDriveLocationStore) ListCurrentByOwner(ctx context.Context, ownerUserID string) ([]*model.DriveFileLocation, error) {
	return p.repo.ListCurrentByOwner(ctx, ownerUserID)
}

func (p *PGDriveLocationStore) DeleteByEntity(ctx context.Context, entityType, entityID string) error {
	return p.repo.DeleteByEntity(ctx, entityType, entityID)
}

// MemoryDriveLocationStore implementa DriveLocationStore en memoria para tests.
type MemoryDriveLocationStore struct {
	mu   sync.RWMutex
	rows map[string]*model.DriveFileLocation // key: entityType:entityID:email
}

func NewMemoryDriveLocationStore() *MemoryDriveLocationStore {
	return &MemoryDriveLocationStore{rows: make(map[string]*model.DriveFileLocation)}
}

func locKey(entityType, entityID, email string) string {
	return entityType + ":" + entityID + ":" + strings.ToLower(strings.TrimSpace(email))
}

func (m *MemoryDriveLocationStore) SetCurrent(ctx context.Context, ownerUserID, entityType, entityID, driveAccountEmail, externalFileID string, fileURL *string) error {
	email := strings.ToLower(strings.TrimSpace(driveAccountEmail))
	if email == "" || strings.TrimSpace(externalFileID) == "" {
		return nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, row := range m.rows {
		if row.EntityType == entityType && row.EntityID == entityID && row.DriveAccountEmail != email {
			row.IsCurrent = false
		}
	}
	var urlCopy *string
	if fileURL != nil {
		v := *fileURL
		urlCopy = &v
	}
	m.rows[locKey(entityType, entityID, email)] = &model.DriveFileLocation{
		OwnerUserID:       ownerUserID,
		EntityType:        entityType,
		EntityID:          entityID,
		DriveAccountEmail: email,
		ExternalFileID:    strings.TrimSpace(externalFileID),
		FileURL:           urlCopy,
		IsCurrent:         true,
		UpdatedAt:         time.Now().UTC(),
	}
	return nil
}

func (m *MemoryDriveLocationStore) GetByAccount(ctx context.Context, entityType, entityID, driveAccountEmail string) (*model.DriveFileLocation, error) {
	email := strings.ToLower(strings.TrimSpace(driveAccountEmail))
	if email == "" {
		return nil, nil
	}
	m.mu.RLock()
	defer m.mu.RUnlock()
	row, ok := m.rows[locKey(entityType, entityID, email)]
	if !ok {
		return nil, nil
	}
	cop := *row
	return &cop, nil
}

func (m *MemoryDriveLocationStore) GetCurrent(ctx context.Context, entityType, entityID string) (*model.DriveFileLocation, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	for _, row := range m.rows {
		if row.EntityType == entityType && row.EntityID == entityID && row.IsCurrent {
			cop := *row
			return &cop, nil
		}
	}
	return nil, nil
}

func (m *MemoryDriveLocationStore) ListCurrentByOwner(ctx context.Context, ownerUserID string) ([]*model.DriveFileLocation, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	var out []*model.DriveFileLocation
	for _, row := range m.rows {
		if row.OwnerUserID == ownerUserID && row.IsCurrent {
			cop := *row
			out = append(out, &cop)
		}
	}
	return out, nil
}

func (m *MemoryDriveLocationStore) DeleteByEntity(ctx context.Context, entityType, entityID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	for k, row := range m.rows {
		if row.EntityType == entityType && row.EntityID == entityID {
			delete(m.rows, k)
		}
	}
	return nil
}

// MemoryDriveAccountResolver implementa DriveAccountResolver en memoria para tests.
type MemoryDriveAccountResolver struct {
	mu     sync.RWMutex
	emails map[string]string
}

func NewMemoryDriveAccountResolver() *MemoryDriveAccountResolver {
	return &MemoryDriveAccountResolver{emails: make(map[string]string)}
}

func (m *MemoryDriveAccountResolver) SetEmail(userID, email string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	email = strings.ToLower(strings.TrimSpace(email))
	if email == "" {
		delete(m.emails, userID)
		return
	}
	m.emails[userID] = email
}

func (m *MemoryDriveAccountResolver) ConnectedDriveEmail(ctx context.Context, userID string) (string, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.emails[userID], nil
}
