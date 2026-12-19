package model

import "time"

// NoteAccessResponse separates application permissions from remote Drive access.
type NoteAccessResponse struct {
	CanRead                 bool    `json:"can_read"`
	CanWrite                bool    `json:"can_write"`
	Visibility              string  `json:"visibility"`
	AccessMode              string  `json:"access_mode"` // owner | public | link | restricted
	DriveSyncStatus         string  `json:"drive_sync_status"`
	DriveAccessVerified     bool    `json:"drive_access_verified"`
	DriveConnectionRequired bool    `json:"drive_connection_required"`
	DriveURL                *string `json:"drive_url"`
}

type Note struct {
	ID               string   `json:"id"`
	UserID           string   `json:"user_id"`
	SubjectID        *string  `json:"subject_id,omitempty"`
	Title            string   `json:"title"`
	Tags             []string `json:"tags,omitempty"`
	ExternalFileID   *string  `json:"external_file_id,omitempty"`
	Visibility       string   `json:"visibility"` // public | private
	LikesCount       int      `json:"likes_count"`
	ForkedFromNoteID *string  `json:"forked_from_note_id,omitempty"`
	SyncStatus       string   `json:"sync_status,omitempty"` // synced | failed_sync
	// Version es el contador de versionado optimista: se incrementa en cada
	// Update de metadata y permite detectar escrituras concurrentes (409).
	Version   int64     `json:"version"`
	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`
	// Content se descarga de Drive, no está en PG. Solo para respuestas GET.
	Content *string `json:"content,omitempty"`
}

// PublicNote es la fila mínima de un apunte público de un autor (base de
// GET /public-users/:public_id/notes).
// Excluye deliberadamente external_file_id, sync_status, forked_from_note_id,
// content (Markdown) y cualquier identificador interno de Drive: el listado
// público solo alimenta tarjetas/resúmenes. La consulta del repositorio
// selecciona únicamente estas columnas.
type PublicNote struct {
	ID         string    `json:"id"`
	UserID     string    `json:"user_id"`
	SubjectID  *string   `json:"subject_id,omitempty"`
	Title      string    `json:"title"`
	Tags       []string  `json:"tags,omitempty"`
	Visibility string    `json:"visibility"`
	LikesCount int       `json:"likes_count"`
	Version    int64     `json:"version"`
	CreatedAt  time.Time `json:"created_at"`
	UpdatedAt  time.Time `json:"updated_at"`
}

// PublicSnapshotAttachment es un adjunto congelado dentro de un enlace
// público. DataURL contiene el binario embebido para que el visor no dependa
// de Google Drive ni de la sesión del autor.
type PublicSnapshotAttachment struct {
	ID            string `json:"id"`
	FileName      string `json:"file_name,omitempty"`
	FileType      string `json:"file_type"`
	FileSizeBytes int    `json:"file_size_bytes,omitempty"`
	IsInline      bool   `json:"is_inline"`
	DataURL       string `json:"data_url"`
}

// PublicNoteSnapshot es la copia inmutable que sirve un enlace público. No
// guarda referencias al apunte vivo: cambios posteriores de título, contenido
// o visibilidad no afectan a los enlaces ya creados.
type PublicNoteSnapshot struct {
	Token       string                     `json:"-"`
	NoteID      string                     `json:"-"`
	AuthorID    string                     `json:"-"`
	Title       string                     `json:"title"`
	Content     string                     `json:"content"`
	Attachments []PublicSnapshotAttachment `json:"attachments"`
	CreatedAt   time.Time                  `json:"created_at"`
}

// PublicShareLink es la respuesta de crear un enlace público.
type PublicShareLink struct {
	Token     string    `json:"token"`
	URL       string    `json:"url,omitempty"`
	CreatedAt time.Time `json:"created_at"`
}

type Attachment struct {
	ID             string  `json:"id"`
	NoteID         string  `json:"note_id"`
	ExternalFileID string  `json:"external_file_id"`
	FileURL        string  `json:"file_url"`
	FileType       string  `json:"file_type"`
	FileName       *string `json:"file_name,omitempty"`
	FileSizeBytes  *int    `json:"file_size_bytes,omitempty"`
	IsInline       bool    `json:"is_inline"`
	// CopiedFromAttachmentID es la procedencia lógica cuando esta fila nació
	// al copiar un apunte. No se expone en la API: solo se usa para
	// idempotencia/trazabilidad interna del copiado.
	CopiedFromAttachmentID *string   `json:"-"`
	CreatedAt              time.Time `json:"created_at"`
}

type SavedNote struct {
	ID      string    `json:"id"`
	UserID  string    `json:"user_id"`
	NoteID  string    `json:"note_id"`
	SavedAt time.Time `json:"saved_at"`
}

// NoteTombstone es la lápida de un apunte borrado (notes.note_tombstones):
// metadata mínima para distinguir "eliminado por el autor" (410) de "nunca
// existió" (404) y para titular los guardados que quedaron huérfanos.
type NoteTombstone struct {
	NoteID      string    `json:"note_id"`
	OwnerUserID string    `json:"owner_user_id"`
	Title       string    `json:"title"`
	SubjectID   *string   `json:"subject_id,omitempty"`
	Visibility  string    `json:"visibility"`
	DeletedAt   time.Time `json:"deleted_at"`
}

// NoteInteractions son los contadores exactos y el estado del solicitante
// sobre un apunte (likes y guardados).
type NoteInteractions struct {
	NoteID     string `json:"note_id"`
	LikesCount int    `json:"likes_count"`
	SavesCount int    `json:"saves_count"`
	IsLiked    bool   `json:"is_liked"`
	IsSaved    bool   `json:"is_saved"`
}

// Motivos por los que un guardado deja de estar disponible.
const (
	UnavailableDeleted  = "deleted"   // el autor borró el apunte
	UnavailableNoAccess = "no_access" // el autor lo volvió privado / retiró el share
)

// SavedNoteView es un elemento de GET /notes/saved: el guardado más la
// metadata del apunte original. Si el original ya no es accesible,
// IsAvailable=false y UnavailableReason explica por qué; la referencia se
// conserva para que el usuario pueda quitarla de sus guardados.
//
// AuthorID (UUID interno del autor) NO se serializa: solo se usa en el
// servidor (filtros author_id/scope, is_own y resolución del código
// público). El autor se identifica en la API por author_public_id.
type SavedNoteView struct {
	SavedID           string     `json:"saved_id"`
	NoteID            string     `json:"note_id"`
	SavedAt           time.Time  `json:"saved_at"`
	IsAvailable       bool       `json:"is_available"`
	UnavailableReason string     `json:"unavailable_reason,omitempty"`
	Title             string     `json:"title"`
	AuthorID          string     `json:"-"`
	SubjectID         *string    `json:"subject_id,omitempty"`
	Visibility        string     `json:"visibility,omitempty"`
	LikesCount        int        `json:"likes_count"`
	SavesCount        int        `json:"saves_count"`
	IsLiked           bool       `json:"is_liked"`
	IsSaved           bool       `json:"is_saved"`
	IsOwn             bool       `json:"is_own"`
	UpdatedAt         *time.Time `json:"updated_at,omitempty"`
	DeletedAt         *time.Time `json:"deleted_at,omitempty"`

	// AuthorPublicID es el código público del autor (Identity). Es lo que la
	// interfaz muestra; se omite si Identity no lo pudo resolver.
	AuthorPublicID string `json:"author_public_id,omitempty"`
}

// PublicNoteView es un elemento de GET /notes/public: apunte público de otro
// usuario con sus contadores y el estado del solicitante. UserID (UUID interno
// del autor) NO se serializa; el autor se identifica por author_public_id.
type PublicNoteView struct {
	ID         string    `json:"id"`
	UserID     string    `json:"-"`
	Title      string    `json:"title"`
	Tags       []string  `json:"tags"`
	SubjectID  *string   `json:"subject_id,omitempty"`
	Visibility string    `json:"visibility"`
	LikesCount int       `json:"likes_count"`
	SavesCount int       `json:"saves_count"`
	IsLiked    bool      `json:"is_liked"`
	IsSaved    bool      `json:"is_saved"`
	CreatedAt  time.Time `json:"created_at"`
	UpdatedAt  time.Time `json:"updated_at"`

	// AuthorPublicID es el código público del autor; ver SavedNoteView.
	AuthorPublicID string `json:"author_public_id,omitempty"`
}

// AuthorPublicProfile es el subconjunto público y seguro del autor que Notes
// expone en listados (además del código público). Nunca incluye email ni UUID
// interno: solo public_id, nombre visible y miniatura de foto data URL.
type AuthorPublicProfile struct {
	PublicID    string
	DisplayName string
	PhotoURL    string
}

// PublicProfileNoteView es un elemento de GET /public-users/:public_id/notes.
// Omite deliberadamente user_id (UUID interno) y cualquier identificador de
// Drive: el autor solo se identifica por el public_id de la ruta.
type PublicProfileNoteView struct {
	ID         string    `json:"id"`
	Title      string    `json:"title"`
	Tags       []string  `json:"tags"`
	SubjectID  *string   `json:"subject_id,omitempty"`
	Visibility string    `json:"visibility"`
	LikesCount int       `json:"likes_count"`
	SavesCount int       `json:"saves_count"`
	IsLiked    bool      `json:"is_liked"`
	IsSaved    bool      `json:"is_saved"`
	CreatedAt  time.Time `json:"created_at"`
	UpdatedAt  time.Time `json:"updated_at"`

	// IsOwn indica que el solicitante es el autor (p. ej. al buscar su propio
	// código): la interfaz oculta «Guardar» sin conocer el UUID.
	IsOwn bool `json:"is_own"`
}

type NoteLike struct {
	ID        string    `json:"id"`
	NoteID    string    `json:"note_id"`
	UserID    string    `json:"user_id"`
	CreatedAt time.Time `json:"created_at"`
}

type SharedNote struct {
	ID                      string    `json:"id"`
	NoteID                  string    `json:"note_id"`
	GroupID                 string    `json:"group_id"`
	IsAdminNote             bool      `json:"is_admin_note"`
	AccessMode              string    `json:"access_mode"` // link | restricted
	AuthorFollowersSnapshot int       `json:"author_followers_snapshot"`
	PermissionSyncStatus    string    `json:"permission_sync_status,omitempty"` // in_sync | pending | failed
	SharedAt                time.Time `json:"shared_at"`
}

// Valores de sincronización de permisos: aplican tanto a
// notes.shared_notes.permission_sync_status como a
// notes.drive_managed_permissions.sync_status.
const (
	PermissionSyncInSync  = "in_sync"
	PermissionSyncPending = "pending"
	PermissionSyncFailed  = "failed"
)

// Tipos de principal de notes.drive_managed_permissions.
const (
	PermissionPrincipalAnyone = "anyone"
	PermissionPrincipalEmail  = "email"
)

// DriveManagedPermission es la fila de notas.drive_managed_permissions: el
// estado deseado/observado de un permiso de Drive administrado por Notes para
// una nota. Notes es dueño de estos permisos (no de los que el usuario otorgue
// manualmente); el reconciliador los converge contra el ACL remoto.
type DriveManagedPermission struct {
	ID                string    `json:"id"`
	NoteID            string    `json:"note_id"`
	ExternalFileID    string    `json:"external_file_id"`
	PrincipalType     string    `json:"principal_type"` // anyone | email
	PrincipalKey      string    `json:"principal_key"`  // "" para anyone; email normalizado
	DrivePermissionID *string   `json:"drive_permission_id,omitempty"`
	Role              string    `json:"role"`
	SyncStatus        string    `json:"sync_status"` // in_sync | pending | failed
	CreatedAt         time.Time `json:"created_at"`
	UpdatedAt         time.Time `json:"updated_at"`
}

// AccountDeletionGroupNote is a durable note-level unit of Social's group
// cleanup. It intentionally has no foreign keys: the queue must survive a
// deleted group or share row until Drive confirms the ACL change.
type AccountDeletionGroupNote struct {
	NoteID       string
	GroupDeleted bool
}

// IdempotencyKey es una fila de notes.idempotency_keys: la intención durable de
// una operación (create/copy/update). status='in_progress' representa el claim
// vigente (expires_at actúa como lease para recuperación tras crash);
// status='completed' permite reenviar la misma respuesta mientras request_hash
// coincida con el payload original; status='recoverable' señala un fallo
// posterior a la inserción local (recurso ya persistido): un reintento
// inmediato con el mismo request_hash reclama el recurso preexistente sin
// esperar a expires_at, y un hash distinto es 409 Conflict.
type IdempotencyKey struct {
	UserID         string    `json:"user_id"`
	Operation      string    `json:"operation"`
	IdempotencyKey string    `json:"idempotency_key"`
	ResourceID     *string   `json:"resource_id,omitempty"`
	RequestHash    string    `json:"request_hash"`
	Status         string    `json:"status"`
	ExpiresAt      time.Time `json:"expires_at"`
}

const (
	IdempotencyStatusInProgress = "in_progress"
	IdempotencyStatusCompleted  = "completed"
	// IdempotencyStatusRecoverable marca un fallo DESPUÉS de insertar el recurso
	// local (Drive/timeout/OAuth): la nota ya existe y el reintento inmediato con
	// la misma clave debe retomarla, nunca duplicarla.
	IdempotencyStatusRecoverable = "recoverable"
)

// NoteDriveCleanup is captured before metadata cascades, in the delete transaction.
// It is also returned for immediate best-effort cleanup; the outbox remains durable.
type NoteDriveCleanup struct {
	FileID      string
	Attachments []AttachmentDriveCleanup
}
type AttachmentDriveCleanup struct {
	ID             string
	ExternalFileID string
}

// ReconcileSummary es el resultado de ReconcileDriveDeletions: conteos de lo
// eliminado tras confirmación inequívoca en Drive, IDs de notas removidas
// (propias, no sensibles) para refresco local, y pendientes por errores
// temporales (nada se borró por ellos).
type ReconcileSummary struct {
	RemovedNotes       int
	RemovedAttachments int
	Pending            int
	RemovedNoteIDs     []string
}

// Tipos de entidad en notes.drive_file_locations.
const (
	DriveEntityNote       = "note"
	DriveEntityAttachment = "attachment"
)

// DriveFileLocation registra en qué archivo de una cuenta Google Drive
// específica vive una nota o un adjunto, permitiendo migración A -> B y
// regreso A -> B -> C -> A sin duplicar archivos en Drive.
type DriveFileLocation struct {
	OwnerUserID       string    `json:"-"`
	EntityType        string    `json:"-"`
	EntityID          string    `json:"-"`
	DriveAccountEmail string    `json:"-"`
	ExternalFileID    string    `json:"-"`
	FileURL           *string   `json:"-"`
	IsCurrent         bool      `json:"-"`
	UpdatedAt         time.Time `json:"-"`
}
