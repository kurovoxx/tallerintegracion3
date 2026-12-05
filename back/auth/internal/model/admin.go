package model

import "time"

// Roles y estados de plataforma (identity.users.platform_role / status).
// El rol "admin" de grupos vive en social y es otra cosa.
const (
	PlatformRoleUser  = "user"
	PlatformRoleAdmin = "admin"

	UserStatusActive    = "active"
	UserStatusSuspended = "suspended"
)

// AdminUser es la fila del listado de usuarios del panel de administración.
type AdminUser struct {
	ID            string     `json:"id"`
	Email         string     `json:"email"`
	PublicID      string     `json:"public_id"`
	DisplayName   *string    `json:"display_name"`
	Institution   *string    `json:"institution"`
	PlatformRole  string     `json:"platform_role"`
	Status        string     `json:"status"`
	EmailVerified bool       `json:"email_verified"`
	SuspendedAt   *time.Time `json:"suspended_at"`
	CreatedAt     time.Time  `json:"created_at"`
}

// AdminUsersPage es una página del listado con el total filtrado.
type AdminUsersPage struct {
	Items  []AdminUser `json:"items"`
	Total  int         `json:"total"`
	Limit  int         `json:"limit"`
	Offset int         `json:"offset"`
}

// AdminUserStats son conteos de identity (siempre disponibles).
type AdminUserStats struct {
	Total      int `json:"total"`
	Active     int `json:"active"`
	Suspended  int `json:"suspended"`
	Admins     int `json:"admins"`
	Verified   int `json:"verified"`
	NewLast7d  int `json:"new_last_7d"`
	NewLast30d int `json:"new_last_30d"`
}

// AdminPlatformStats son conteos de otros esquemas (solo lectura). Cada
// campo es nil si ese esquema no está disponible: el panel no falla entero.
type AdminPlatformStats struct {
	Curricula   *int `json:"curricula"`
	Subjects    *int `json:"subjects"`
	Notes       *int `json:"notes"`
	PublicNotes *int `json:"public_notes"`
	Groups      *int `json:"groups"`
}

type AdminOverview struct {
	Users       AdminUserStats     `json:"users"`
	Platform    AdminPlatformStats `json:"platform"`
	GeneratedAt time.Time          `json:"generated_at"`
}

// AdminPublicNote es un apunte público para la vista de moderación.
type AdminPublicNote struct {
	ID          string    `json:"id"`
	Title       string    `json:"title"`
	AuthorID    string    `json:"author_id"`
	AuthorEmail *string   `json:"author_email"`
	AuthorName  *string   `json:"author_name"`
	AuthorState *string   `json:"author_status"`
	LikesCount  int       `json:"likes_count"`
	CreatedAt   time.Time `json:"created_at"`
}

// AdminGroup es un grupo para la vista de moderación.
type AdminGroup struct {
	ID           string    `json:"id"`
	Name         string    `json:"name"`
	OwnerID      string    `json:"owner_id"`
	OwnerEmail   *string   `json:"owner_email"`
	OwnerName    *string   `json:"owner_name"`
	MembersCount int       `json:"members_count"`
	CreatedAt    time.Time `json:"created_at"`
}
