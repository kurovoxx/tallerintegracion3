package service

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/repository"
)

// Adaptadores PG que implementan Store interfaces usando repository + pool.

type PGNoteStore struct {
	repo *repository.NoteRepository
	pool *pgxpool.Pool
}

func NewPGNoteStore(pool *pgxpool.Pool) *PGNoteStore {
	return &PGNoteStore{repo: repository.NewNoteRepository(pool), pool: pool}
}
func (p *PGNoteStore) Create(ctx context.Context, noteID string, userID string, subjectID *string, title string, externalFileID *string, visibility string, forkedFrom *string, syncStatus string) (*model.Note, error) {
	return p.repo.Create(ctx, nil, noteID, userID, subjectID, title, externalFileID, visibility, forkedFrom, syncStatus)
}
func (p *PGNoteStore) GetByID(ctx context.Context, id string) (*model.Note, error) {
	return p.repo.GetByID(ctx, nil, id)
}
func (p *PGNoteStore) GetByUserAndForkedFrom(ctx context.Context, userID, forkedFromNoteID string) (*model.Note, error) {
	return p.repo.GetByUserAndForkedFrom(ctx, nil, userID, forkedFromNoteID)
}
func (p *PGNoteStore) ListByUser(ctx context.Context, userID, cursor string, limit int) ([]*model.Note, string, error) {
	return p.repo.ListByUser(ctx, nil, userID, cursor, limit)
}
func (p *PGNoteStore) ListPublicByUser(ctx context.Context, userID, cursor string, limit int) ([]*model.PublicNote, string, error) {
	return p.repo.ListPublicByUser(ctx, nil, userID, cursor, limit)
}
func (p *PGNoteStore) Update(ctx context.Context, id string, title *string, visibility *string, expectedVersion int64) (*model.Note, error) {
	return p.repo.Update(ctx, nil, id, title, visibility, expectedVersion)
}
func (p *PGNoteStore) UpdateWithTags(ctx context.Context, id string, title *string, visibility *string, tags []string, expectedVersion int64) (*model.Note, error) {
	return p.repo.UpdateWithTags(ctx, nil, id, title, visibility, tags, expectedVersion)
}
func (p *PGNoteStore) Delete(ctx context.Context, id string) error {
	return p.repo.Delete(ctx, nil, id)
}
func (p *PGNoteStore) ListPublic(ctx context.Context, excludeUserID, query, subjectID, tag, cursor string, limit int) ([]*model.Note, string, error) {
	return p.repo.ListPublic(ctx, nil, excludeUserID, query, subjectID, tag, cursor, limit)
}
func (p *PGNoteStore) SetTags(ctx context.Context, noteID, userID string, tags []string) error {
	return p.repo.SetTags(ctx, noteID, userID, tags)
}
func (p *PGNoteStore) GetTombstone(ctx context.Context, noteID string) (*model.NoteTombstone, error) {
	return p.repo.GetTombstone(ctx, nil, noteID)
}
func (p *PGNoteStore) IncrementLikes(ctx context.Context, noteID string, delta int) error {
	return p.repo.IncrementLikes(ctx, nil, noteID, delta)
}
func (p *PGNoteStore) UpdateExternalFileID(ctx context.Context, noteID, fileID string) error {
	return p.repo.UpdateExternalFileID(ctx, nil, noteID, fileID)
}

// GetPendingSyncNotes expone la consulta de notas pendientes (pending_drive /
// failed_sync) para el reconciliador. El filtro anti-race por estado y
// antigüedad se aplica en ReconcilePendingNotes.
func (p *PGNoteStore) GetPendingSyncNotes(ctx context.Context) ([]*model.Note, error) {
	return p.repo.GetPendingSyncNotes(ctx, nil)
}

type PGPublicSnapshotStore struct {
	repo *repository.PublicSnapshotRepository
}

func NewPGPublicSnapshotStore(pool *pgxpool.Pool) *PGPublicSnapshotStore {
	return &PGPublicSnapshotStore{repo: repository.NewPublicSnapshotRepository(pool)}
}

func (p *PGPublicSnapshotStore) Create(ctx context.Context, snapshot *model.PublicNoteSnapshot) error {
	return p.repo.Create(ctx, snapshot)
}

func (p *PGPublicSnapshotStore) GetByToken(ctx context.Context, token string) (*model.PublicNoteSnapshot, error) {
	return p.repo.GetByToken(ctx, token)
}

type PGAttachmentStore struct {
	repo *repository.AttachmentRepository
}

func NewPGAttachmentStore(pool *pgxpool.Pool) *PGAttachmentStore {
	return &PGAttachmentStore{repo: repository.NewAttachmentRepository(pool)}
}
func (p *PGAttachmentStore) Create(ctx context.Context, noteID, externalFileID, fileURL, fileType string, fileName *string, fileSize *int, isInline bool) (*model.Attachment, error) {
	return p.repo.Create(ctx, nil, noteID, externalFileID, fileURL, fileType, fileName, fileSize, isInline)
}
func (p *PGAttachmentStore) CreateWithID(ctx context.Context, id, noteID, externalFileID, fileURL, fileType string, fileName *string, fileSize *int, isInline bool) (*model.Attachment, error) {
	return p.repo.CreateWithID(ctx, nil, id, noteID, externalFileID, fileURL, fileType, fileName, fileSize, isInline)
}
func (p *PGAttachmentStore) UpdateDriveFile(ctx context.Context, id, externalFileID, fileURL string) (*model.Attachment, error) {
	return p.repo.UpdateDriveFile(ctx, nil, id, externalFileID, fileURL)
}
func (p *PGAttachmentStore) GetByID(ctx context.Context, id string) (*model.Attachment, error) {
	return p.repo.GetByID(ctx, nil, id)
}
func (p *PGAttachmentStore) CreateCopy(ctx context.Context, noteID, externalFileID, fileURL, fileType string, fileName *string, fileSize *int, isInline bool, copiedFromAttachmentID string) (*model.Attachment, error) {
	return p.repo.CreateCopy(ctx, nil, noteID, externalFileID, fileURL, fileType, fileName, fileSize, isInline, copiedFromAttachmentID)
}
func (p *PGAttachmentStore) GetByNoteAndSource(ctx context.Context, noteID, sourceAttachmentID string) (*model.Attachment, error) {
	return p.repo.GetByNoteAndSource(ctx, nil, noteID, sourceAttachmentID)
}
func (p *PGAttachmentStore) ListByNote(ctx context.Context, noteID string) ([]*model.Attachment, error) {
	return p.repo.ListByNote(ctx, nil, noteID)
}
func (p *PGAttachmentStore) Delete(ctx context.Context, id string) error {
	return p.repo.Delete(ctx, nil, id)
}

type PGSavedStore struct {
	repo *repository.SavedRepository
}

func NewPGSavedStore(pool *pgxpool.Pool) *PGSavedStore {
	return &PGSavedStore{repo: repository.NewSavedRepository(pool)}
}
func (p *PGSavedStore) Save(ctx context.Context, userID, noteID string) (*model.SavedNote, error) {
	return p.repo.Save(ctx, nil, userID, noteID)
}
func (p *PGSavedStore) Exists(ctx context.Context, userID, noteID string) (bool, error) {
	return p.repo.Exists(ctx, nil, userID, noteID)
}
func (p *PGSavedStore) Delete(ctx context.Context, userID, noteID string) error {
	return p.repo.Delete(ctx, nil, userID, noteID)
}
func (p *PGSavedStore) ListByUser(ctx context.Context, userID string) ([]*model.SavedNote, error) {
	return p.repo.ListByUser(ctx, nil, userID)
}
func (p *PGSavedStore) CountByNote(ctx context.Context, noteID string) (int, error) {
	return p.repo.CountByNote(ctx, nil, noteID)
}
func (p *PGSavedStore) CountByNotes(ctx context.Context, noteIDs []string) (map[string]int, error) {
	return p.repo.CountByNotes(ctx, nil, noteIDs)
}
func (p *PGSavedStore) ExistsByNotes(ctx context.Context, userID string, noteIDs []string) (map[string]bool, error) {
	return p.repo.ExistsByNotes(ctx, nil, userID, noteIDs)
}

type PGLikeStore struct {
	repo *repository.LikeRepository
}

func NewPGLikeStore(pool *pgxpool.Pool) *PGLikeStore {
	return &PGLikeStore{repo: repository.NewLikeRepository(pool)}
}
func (p *PGLikeStore) Create(ctx context.Context, noteID, userID string) (*model.NoteLike, error) {
	return p.repo.Create(ctx, nil, noteID, userID)
}
func (p *PGLikeStore) Delete(ctx context.Context, noteID, userID string) (bool, error) {
	return p.repo.Delete(ctx, nil, noteID, userID)
}
func (p *PGLikeStore) Exists(ctx context.Context, noteID, userID string) (bool, error) {
	return p.repo.Exists(ctx, nil, noteID, userID)
}
func (p *PGLikeStore) ExistsByNotes(ctx context.Context, userID string, noteIDs []string) (map[string]bool, error) {
	return p.repo.ExistsByNotes(ctx, nil, userID, noteIDs)
}
func (p *PGLikeStore) LikeAtomic(ctx context.Context, noteID, userID string) error {
	return p.repo.LikeAtomic(ctx, noteID, userID)
}
func (p *PGLikeStore) UnlikeAtomic(ctx context.Context, noteID, userID string) error {
	return p.repo.UnlikeAtomic(ctx, noteID, userID)
}

type PGSharedStore struct {
	repo *repository.SharedRepository
}

func NewPGSharedStore(pool *pgxpool.Pool) *PGSharedStore {
	return &PGSharedStore{repo: repository.NewSharedRepository(pool)}
}
func (p *PGSharedStore) Create(ctx context.Context, noteID, groupID string, isAdminNote bool, accessMode string, followersSnapshot int) (*model.SharedNote, error) {
	return p.repo.Create(ctx, nil, noteID, groupID, isAdminNote, accessMode, followersSnapshot)
}
func (p *PGSharedStore) GetByID(ctx context.Context, id string) (*model.SharedNote, error) {
	return p.repo.GetByID(ctx, nil, id)
}
func (p *PGSharedStore) ListByNote(ctx context.Context, noteID string) ([]*model.SharedNote, error) {
	return p.repo.ListByNote(ctx, nil, noteID)
}
func (p *PGSharedStore) ListByGroup(ctx context.Context, groupID string, limit int, cursor string) ([]*model.SharedNote, string, error) {
	return p.repo.ListByGroup(ctx, nil, groupID, limit, cursor)
}
func (p *PGSharedStore) Delete(ctx context.Context, id string) error {
	return p.repo.Delete(ctx, nil, id)
}
func (p *PGSharedStore) DeleteAllByNote(ctx context.Context, noteID string) error {
	return p.repo.DeleteAllByNote(ctx, nil, noteID)
}
func (p *PGSharedStore) DeleteByUserAndGroup(ctx context.Context, userID, groupID string) error {
	return p.repo.DeleteByUserAndGroup(ctx, nil, userID, groupID)
}
func (p *PGSharedStore) HasAccess(ctx context.Context, noteID, groupID string) (bool, error) {
	return p.repo.HasAccess(ctx, nil, noteID, groupID)
}
func (p *PGSharedStore) HasAnyShare(ctx context.Context, noteID string) (bool, error) {
	return p.repo.HasAnyShare(ctx, nil, noteID)
}

func (p *PGSharedStore) UpdatePermissionSyncStatus(ctx context.Context, id, status string) error {
	return p.repo.UpdatePermissionSyncStatus(ctx, nil, id, status)
}

func (p *PGSharedStore) UpdateNotePermissionSyncStatus(ctx context.Context, noteID, status string) error {
	return p.repo.UpdateNotePermissionSyncStatus(ctx, nil, noteID, status)
}

func (p *PGSharedStore) ListNotesWithPendingPermissionSync(ctx context.Context, limit int) ([]string, error) {
	return p.repo.ListNotesWithPendingPermissionSync(ctx, nil, limit)
}

func (p *PGSharedStore) ListNotesWithRestrictedShares(ctx context.Context, limit int, afterNoteID string) ([]string, error) {
	return p.repo.ListNotesWithRestrictedShares(ctx, nil, limit, afterNoteID)
}

func (p *PGSharedStore) ListNotesWithLinkShares(ctx context.Context, limit int, afterNoteID string) ([]string, error) {
	return p.repo.ListNotesWithLinkShares(ctx, nil, limit, afterNoteID)
}

func (p *PGSharedStore) ListManagedPermissions(ctx context.Context, noteID string) ([]*model.DriveManagedPermission, error) {
	return p.repo.ListManagedPermissions(ctx, nil, noteID)
}

func (p *PGSharedStore) UpsertManagedPermission(ctx context.Context, permission *model.DriveManagedPermission) (*model.DriveManagedPermission, error) {
	return p.repo.UpsertManagedPermission(ctx, nil, permission)
}

func (p *PGSharedStore) DeleteManagedPermission(ctx context.Context, noteID, principalType, principalKey string) error {
	return p.repo.DeleteManagedPermission(ctx, nil, noteID, principalType, principalKey)
}

func (p *PGSharedStore) DeleteManagedPermissionsByNote(ctx context.Context, noteID string) error {
	return p.repo.DeleteManagedPermissionsByNote(ctx, nil, noteID)
}

func (p *PGSharedStore) MarkManagedPermissionsPending(ctx context.Context, noteID string) error {
	return p.repo.MarkManagedPermissionsPending(ctx, nil, noteID)
}

// WithNoteLock serializa por nota (lock distribuido pg_advisory_xact_lock) las
// mutaciones del estado deseado de ACL, compartido entre réplicas.
func (p *PGSharedStore) WithNoteLock(ctx context.Context, noteID string, fn func(ctx context.Context) error) error {
	return p.repo.WithNoteLock(ctx, noteID, fn)
}

func (p *PGNoteStore) EnqueueDriveOperation(ctx context.Context, op, noteID, attID, fileID, ownerUserID string, payload map[string]any) error {
	return p.repo.EnqueueDriveOperation(ctx, nil, op, noteID, attID, fileID, ownerUserID, payload)
}

func (p *PGNoteStore) ClaimDriveOperations(ctx context.Context, limit int, lockDuration time.Duration) ([]*model.DriveOperation, error) {
	return p.repo.ClaimDriveOperations(ctx, limit, lockDuration)
}

func (p *PGNoteStore) CompleteDriveOperation(ctx context.Context, id string) error {
	return p.repo.CompleteDriveOperation(ctx, id)
}

func (p *PGNoteStore) FailDriveOperation(ctx context.Context, id, errStr string, nextAttempt time.Time) error {
	return p.repo.FailDriveOperation(ctx, id, errStr, nextAttempt)
}

func (p *PGNoteStore) DeleteWithDriveCleanup(ctx context.Context, noteID, requesterID string) (model.NoteDriveCleanup, error) {
	return p.repo.DeleteWithDriveCleanup(ctx, noteID, requesterID)
}

func (p *PGAttachmentStore) DeleteAttachmentWithDriveCleanup(ctx context.Context, noteID, attachmentID, requesterID string) (string, error) {
	return p.repo.DeleteAttachmentWithDriveCleanup(ctx, noteID, attachmentID, requesterID)
}

func (p *PGNoteStore) UpdateSyncStatus(ctx context.Context, noteID, syncStatus string) error {
	return p.repo.UpdateSyncStatus(ctx, nil, noteID, syncStatus)
}

// GetOrClaimIdempotencyKey expone el claim durable de idempotencia (Create/Copy)
// sobre notes.idempotency_keys. preassignedResourceID pre-asocia el recurso
// (noteID) al claim para recuperación lógica tras un crash.
func (p *PGNoteStore) GetOrClaimIdempotencyKey(ctx context.Context, userID, operation, idempotencyKey, requestHash string, preassignedResourceID *string, expiresAt time.Time) (*model.IdempotencyKey, bool, error) {
	return p.repo.GetOrClaimIdempotencyKey(ctx, nil, userID, operation, idempotencyKey, requestHash, preassignedResourceID, expiresAt)
}

// CompleteIdempotencyKey asocia el recurso creado a la clave reclamada.
func (p *PGNoteStore) CompleteIdempotencyKey(ctx context.Context, userID, operation, idempotencyKey, resourceID string) error {
	return p.repo.CompleteIdempotencyKey(ctx, nil, userID, operation, idempotencyKey, resourceID)
}

// DeleteIdempotencyKey libera una clave reclamada cuya operación falló.
func (p *PGNoteStore) DeleteIdempotencyKey(ctx context.Context, userID, operation, idempotencyKey string) error {
	return p.repo.DeleteIdempotencyKey(ctx, nil, userID, operation, idempotencyKey)
}

// MarkIdempotencyRecoverable marca la clave como 'recoverable' tras un fallo
// posterior a la inserción local: preserva el recurso ya persistido para que un
// reintento inmediato lo retome sin duplicar.
func (p *PGNoteStore) MarkIdempotencyRecoverable(ctx context.Context, userID, operation, idempotencyKey, resourceID, lastErr string) error {
	return p.repo.MarkIdempotencyRecoverable(ctx, nil, userID, operation, idempotencyKey, resourceID, lastErr)
}
