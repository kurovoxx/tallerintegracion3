package repository

import (
	"context"
	"errors"
	"fmt"
	"log"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/model"
)

// AdminRepository concentra el SQL del panel de administración (5_2_1).
//
// identity.* es de auth. Las métricas y vistas de ramos, apuntes y grupos
// leen otros esquemas de la misma Postgres SOLO con SELECT agregados o
// listados acotados: nunca escriben fuera de identity. Si un esquema no
// existe o falla, ese dato queda nil y el resto del panel sigue funcionando.
type AdminRepository struct {
	pool *pgxpool.Pool
}

func NewAdminRepository(pool *pgxpool.Pool) *AdminRepository {
	return &AdminRepository{pool: pool}
}

// ErrAdminUserNotFound se devuelve al editar un usuario inexistente.
var ErrAdminUserNotFound = errors.New("admin: user not found")

// AdminSchemaReady indica si la migración 010_platform_admin.sql está aplicada.
func AdminSchemaReady(ctx context.Context, q SchemaQuerier) (bool, error) {
	var ok bool
	err := q.QueryRow(ctx, `
 SELECT count(*) = 2 FROM information_schema.columns
  WHERE table_schema = 'identity' AND table_name = 'users'
    AND column_name IN ('platform_role', 'status')`).Scan(&ok)
	return ok, err
}

// PromoteAdminsByEmail asigna platform_role=admin a los correos dados
// (PLATFORM_ADMIN_EMAILS). Idempotente; devuelve cuántas filas cambiaron.
// No toca cuentas suspendidas: un admin nunca queda suspendido.
func (r *AdminRepository) PromoteAdminsByEmail(ctx context.Context, emails []string) (int64, error) {
	clean := make([]string, 0, len(emails))
	for _, e := range emails {
		if e = strings.ToLower(strings.TrimSpace(e)); e != "" {
			clean = append(clean, e)
		}
	}
	if len(clean) == 0 {
		return 0, nil
	}
	tag, err := r.pool.Exec(ctx, `
		UPDATE identity.users SET platform_role = 'admin'
		WHERE lower(email) = ANY($1) AND platform_role <> 'admin' AND status = 'active'`, clean)
	if err != nil {
		return 0, fmt.Errorf("promote admins: %w", err)
	}
	return tag.RowsAffected(), nil
}

// PlatformAccess devuelve si el usuario es admin y si está suspendido.
// Usuario inexistente: (false, false, nil).
func (r *AdminRepository) PlatformAccess(ctx context.Context, userID string) (isAdmin, suspended bool, err error) {
	var role, status string
	err = r.pool.QueryRow(ctx, `SELECT platform_role, status FROM identity.users WHERE id = $1`, userID).Scan(&role, &status)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, false, nil
	}
	if err != nil {
		return false, false, err
	}
	return role == model.PlatformRoleAdmin, status == model.UserStatusSuspended, nil
}

func (r *AdminRepository) Overview(ctx context.Context) (*model.AdminOverview, error) {
	out := &model.AdminOverview{GeneratedAt: time.Now().UTC()}
	u := &out.Users
	err := r.pool.QueryRow(ctx, `
		SELECT count(*),
		       count(*) FILTER (WHERE status = 'active'),
		       count(*) FILTER (WHERE status = 'suspended'),
		       count(*) FILTER (WHERE platform_role = 'admin'),
		       count(*) FILTER (WHERE email_verified_at IS NOT NULL),
		       count(*) FILTER (WHERE created_at >= now() - interval '7 days'),
		       count(*) FILTER (WHERE created_at >= now() - interval '30 days')
		FROM identity.users`).Scan(&u.Total, &u.Active, &u.Suspended, &u.Admins, &u.Verified, &u.NewLast7d, &u.NewLast30d)
	if err != nil {
		return nil, fmt.Errorf("admin overview users: %w", err)
	}
	p := &out.Platform
	p.Curricula = r.optionalCount(ctx, `SELECT count(*) FROM academic.curricula`)
	p.Subjects = r.optionalCount(ctx, `SELECT count(*) FROM academic.subjects`)
	p.Notes = r.optionalCount(ctx, `SELECT count(*) FROM notes.notes`)
	p.PublicNotes = r.optionalCount(ctx, `SELECT count(*) FROM notes.notes WHERE visibility = 'public'`)
	p.Groups = r.optionalCount(ctx, `SELECT count(*) FROM social.groups`)
	return out, nil
}

func (r *AdminRepository) optionalCount(ctx context.Context, sql string) *int {
	var n int
	if err := r.pool.QueryRow(ctx, sql).Scan(&n); err != nil {
		log.Printf("admin overview: métrica no disponible (%s): %v", sql, err)
		return nil
	}
	return &n
}

// AdminUserFilter filtra el listado. Campos vacíos = sin filtro.
type AdminUserFilter struct {
	Query  string // email, nombre o public_id (ILIKE)
	Role   string
	Status string
	Limit  int
	Offset int
}

const adminUserColumns = `u.id, u.email, u.public_id, p.display_name, p.institution,
	u.platform_role, u.status, u.email_verified_at IS NOT NULL, u.suspended_at, u.created_at`

func scanAdminUser(row pgx.Row) (*model.AdminUser, error) {
	var a model.AdminUser
	if err := row.Scan(&a.ID, &a.Email, &a.PublicID, &a.DisplayName, &a.Institution,
		&a.PlatformRole, &a.Status, &a.EmailVerified, &a.SuspendedAt, &a.CreatedAt); err != nil {
		return nil, err
	}
	return &a, nil
}

func (r *AdminRepository) ListUsers(ctx context.Context, f AdminUserFilter) ([]model.AdminUser, int, error) {
	where := []string{"TRUE"}
	args := []any{}
	if q := strings.TrimSpace(f.Query); q != "" {
		args = append(args, "%"+escapeLike(q)+"%")
		n := len(args)
		where = append(where, fmt.Sprintf(
			"(u.email ILIKE $%d OR p.display_name ILIKE $%d OR u.public_id ILIKE $%d)", n, n, n))
	}
	if f.Role != "" {
		args = append(args, f.Role)
		where = append(where, fmt.Sprintf("u.platform_role = $%d", len(args)))
	}
	if f.Status != "" {
		args = append(args, f.Status)
		where = append(where, fmt.Sprintf("u.status = $%d", len(args)))
	}
	cond := strings.Join(where, " AND ")

	var total int
	if err := r.pool.QueryRow(ctx, `SELECT count(*) FROM identity.users u
		LEFT JOIN identity.profiles p ON p.user_id = u.id WHERE `+cond, args...).Scan(&total); err != nil {
		return nil, 0, fmt.Errorf("admin count users: %w", err)
	}

	args = append(args, f.Limit, f.Offset)
	rows, err := r.pool.Query(ctx, `SELECT `+adminUserColumns+`
		FROM identity.users u LEFT JOIN identity.profiles p ON p.user_id = u.id
		WHERE `+cond+fmt.Sprintf(` ORDER BY u.created_at DESC, u.id LIMIT $%d OFFSET $%d`, len(args)-1, len(args)), args...)
	if err != nil {
		return nil, 0, fmt.Errorf("admin list users: %w", err)
	}
	defer rows.Close()
	items := []model.AdminUser{}
	for rows.Next() {
		a, err := scanAdminUser(rows)
		if err != nil {
			return nil, 0, err
		}
		items = append(items, *a)
	}
	return items, total, rows.Err()
}

func (r *AdminRepository) GetUser(ctx context.Context, id string) (*model.AdminUser, error) {
	a, err := scanAdminUser(r.pool.QueryRow(ctx, `SELECT `+adminUserColumns+`
		FROM identity.users u LEFT JOIN identity.profiles p ON p.user_id = u.id
		WHERE u.id = $1`, id))
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, ErrAdminUserNotFound
	}
	return a, err
}

// UpdateUser cambia rol y/o estado. Al suspender revoca todos los refresh
// tokens del usuario en la misma transacción: no podrá renovar sesión y su
// access token vigente caduca solo (ACCESS_TOKEN_EXPIRES_IN).
func (r *AdminRepository) UpdateUser(ctx context.Context, id string, role, status *string) (*model.AdminUser, error) {
	tx, err := r.pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer func() { _ = tx.Rollback(ctx) }()

	tag, err := tx.Exec(ctx, `
		UPDATE identity.users SET
			platform_role = COALESCE($2, platform_role),
			status = COALESCE($3, status),
			suspended_at = CASE
				WHEN $3::text = 'suspended' AND status <> 'suspended' THEN now()
				WHEN $3::text = 'active' THEN NULL
				ELSE suspended_at END
		WHERE id = $1`, id, role, status)
	if err != nil {
		return nil, fmt.Errorf("admin update user: %w", err)
	}
	if tag.RowsAffected() == 0 {
		return nil, ErrAdminUserNotFound
	}
	if status != nil && *status == model.UserStatusSuspended {
		if _, err := tx.Exec(ctx, `UPDATE identity.refresh_tokens SET revoked = true WHERE user_id = $1 AND NOT revoked`, id); err != nil {
			return nil, fmt.Errorf("admin revoke sessions: %w", err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	return r.GetUser(ctx, id)
}

// ListPublicNotes lista apuntes públicos recientes (lectura de notes.notes)
// con datos del autor para moderar. q filtra por título.
func (r *AdminRepository) ListPublicNotes(ctx context.Context, q string, limit int) ([]model.AdminPublicNote, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT n.id, n.title, n.user_id, u.email, p.display_name, u.status, n.likes_count, n.created_at
		FROM notes.notes n
		LEFT JOIN identity.users u ON u.id = n.user_id
		LEFT JOIN identity.profiles p ON p.user_id = n.user_id
		WHERE n.visibility = 'public' AND ($1 = '' OR n.title ILIKE '%' || $1 || '%')
		ORDER BY n.created_at DESC
		LIMIT $2`, escapeLike(strings.TrimSpace(q)), limit)
	if err != nil {
		return nil, fmt.Errorf("admin list public notes: %w", err)
	}
	defer rows.Close()
	out := []model.AdminPublicNote{}
	for rows.Next() {
		var n model.AdminPublicNote
		if err := rows.Scan(&n.ID, &n.Title, &n.AuthorID, &n.AuthorEmail, &n.AuthorName, &n.AuthorState, &n.LikesCount, &n.CreatedAt); err != nil {
			return nil, err
		}
		out = append(out, n)
	}
	return out, rows.Err()
}

// ListGroups lista grupos recientes (lectura de social.groups) con su dueño.
func (r *AdminRepository) ListGroups(ctx context.Context, q string, limit int) ([]model.AdminGroup, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT g.id, g.name, g.owner_user_id, u.email, p.display_name,
		       (SELECT count(*) FROM social.group_memberships m WHERE m.group_id = g.id),
		       g.created_at
		FROM social.groups g
		LEFT JOIN identity.users u ON u.id = g.owner_user_id
		LEFT JOIN identity.profiles p ON p.user_id = g.owner_user_id
		WHERE ($1 = '' OR g.name ILIKE '%' || $1 || '%')
		ORDER BY g.created_at DESC
		LIMIT $2`, escapeLike(strings.TrimSpace(q)), limit)
	if err != nil {
		return nil, fmt.Errorf("admin list groups: %w", err)
	}
	defer rows.Close()
	out := []model.AdminGroup{}
	for rows.Next() {
		var g model.AdminGroup
		if err := rows.Scan(&g.ID, &g.Name, &g.OwnerID, &g.OwnerEmail, &g.OwnerName, &g.MembersCount, &g.CreatedAt); err != nil {
			return nil, err
		}
		out = append(out, g)
	}
	return out, rows.Err()
}

// escapeLike neutraliza comodines de LIKE en texto del usuario.
func escapeLike(s string) string {
	return strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`).Replace(s)
}
