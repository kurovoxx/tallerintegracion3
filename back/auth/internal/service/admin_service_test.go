package service

import (
	"context"
	"errors"
	"testing"

	"github.com/golang-jwt/jwt/v5"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/utils"
)

// --- Rol de plataforma en Login / Refresh ---------------------------------

type fakePlatformAccess struct {
	admins    map[string]bool
	suspended map[string]bool
	err       error
}

func (f *fakePlatformAccess) PlatformAccess(_ context.Context, userID string) (bool, bool, error) {
	return f.admins[userID], f.suspended[userID], f.err
}

func loginClaims(t *testing.T, token string) jwt.MapClaims {
	t.Helper()
	parsed, _, err := jwt.NewParser().ParseUnverified(token, jwt.MapClaims{})
	if err != nil {
		t.Fatal(err)
	}
	return parsed.Claims.(jwt.MapClaims)
}

func newPlatformAuth(t *testing.T) (*AuthService, *fakePlatformAccess, *JWTService, string) {
	t.Helper()
	repo := newMockUserRepo()
	jwtSvc := newJWTForTest(t)
	svc := NewAuthService(repo, newMockRefreshRepo(), jwtSvc, 900, 604800)
	user, err := svc.Register(context.Background(), "admin@example.invalid", "Pass1234", nil, nil, nil, nil, nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	access := &fakePlatformAccess{admins: map[string]bool{}, suspended: map[string]bool{}}
	svc.SetPlatformAccess(access)
	return svc, access, jwtSvc, user.ID
}

func TestLogin_AdminLlevaClaimPlatformAdmin(t *testing.T) {
	svc, access, jwtSvc, uid := newPlatformAuth(t)
	access.admins[uid] = true

	res, err := svc.Login(context.Background(), "admin@example.invalid", "Pass1234")
	if err != nil {
		t.Fatal(err)
	}
	if loginClaims(t, res.AccessToken)["platform_admin"] != true {
		t.Fatal("el admin debe llevar platform_admin=true")
	}
	u, err := jwtSvc.ValidarAccessToken(res.AccessToken)
	if err != nil || !u.PlatformAdmin || u.ID != uid {
		t.Fatalf("validar: %+v %v", u, err)
	}

	// Al refrescar se re-lee la BD: si pierde el rol, el claim desaparece.
	access.admins[uid] = false
	ref, err := svc.Refresh(context.Background(), res.RefreshToken)
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := loginClaims(t, ref.AccessToken)["platform_admin"]; ok {
		t.Fatal("tras perder el rol el claim no debe aparecer")
	}
}

func TestLogin_UsuarioNormalSinClaim(t *testing.T) {
	svc, _, _, _ := newPlatformAuth(t)
	res, err := svc.Login(context.Background(), "admin@example.invalid", "Pass1234")
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := loginClaims(t, res.AccessToken)["platform_admin"]; ok {
		t.Fatal("un usuario normal no lleva platform_admin")
	}
}

func TestLoginYRefresh_CuentaSuspendida403(t *testing.T) {
	svc, access, _, uid := newPlatformAuth(t)
	res, err := svc.Login(context.Background(), "admin@example.invalid", "Pass1234")
	if err != nil {
		t.Fatal(err)
	}

	access.suspended[uid] = true
	_, err = svc.Login(context.Background(), "admin@example.invalid", "Pass1234")
	assertCode(t, err, utils.ErrAccountSuspended)
	_, err = svc.Refresh(context.Background(), res.RefreshToken)
	assertCode(t, err, utils.ErrAccountSuspended)

	// Credenciales malas no revelan la suspensión.
	_, err = svc.Login(context.Background(), "admin@example.invalid", "Wrong1234")
	assertCode(t, err, utils.ErrInvalidCredentials)
}

func TestLogin_ErrorDeBDNoEmiteToken(t *testing.T) {
	svc, access, _, _ := newPlatformAuth(t)
	access.err = errors.New("db down")
	if _, err := svc.Login(context.Background(), "admin@example.invalid", "Pass1234"); err == nil {
		t.Fatal("sin poder leer el estado no se emite token")
	}
}

func assertCode(t *testing.T, err error, code string) {
	t.Helper()
	var se *ServiceError
	if !errors.As(err, &se) || se.Code != code {
		t.Fatalf("esperaba %s, got %v", code, err)
	}
	if code == utils.ErrAccountSuspended && utils.StatusForCode(code) != 403 {
		t.Fatalf("account_suspended debe ser 403")
	}
}

// --- AdminService ----------------------------------------------------------

type fakeAdminStore struct {
	users       map[string]*model.AdminUser
	lastFilter  repository.AdminUserFilter
	updateCalls int
}

func newFakeAdminStore() *fakeAdminStore {
	return &fakeAdminStore{users: map[string]*model.AdminUser{
		"admin-1": {ID: "admin-1", PlatformRole: model.PlatformRoleAdmin, Status: model.UserStatusActive},
		"admin-2": {ID: "admin-2", PlatformRole: model.PlatformRoleAdmin, Status: model.UserStatusActive},
		"user-1":  {ID: "user-1", PlatformRole: model.PlatformRoleUser, Status: model.UserStatusActive},
	}}
}

func (f *fakeAdminStore) Overview(context.Context) (*model.AdminOverview, error) {
	return &model.AdminOverview{}, nil
}

func (f *fakeAdminStore) ListUsers(_ context.Context, filter repository.AdminUserFilter) ([]model.AdminUser, int, error) {
	f.lastFilter = filter
	return []model.AdminUser{}, 0, nil
}

func (f *fakeAdminStore) GetUser(_ context.Context, id string) (*model.AdminUser, error) {
	u, ok := f.users[id]
	if !ok {
		return nil, repository.ErrAdminUserNotFound
	}
	cp := *u
	return &cp, nil
}

func (f *fakeAdminStore) UpdateUser(_ context.Context, id string, role, status *string) (*model.AdminUser, error) {
	f.updateCalls++
	u := f.users[id]
	if role != nil {
		u.PlatformRole = *role
	}
	if status != nil {
		u.Status = *status
	}
	cp := *u
	return &cp, nil
}

func (f *fakeAdminStore) ListPublicNotes(context.Context, string, int) ([]model.AdminPublicNote, error) {
	return nil, nil
}

func (f *fakeAdminStore) ListGroups(context.Context, string, int) ([]model.AdminGroup, error) {
	return nil, nil
}

func sp(s string) *string { return &s }

func TestAdminUpdateUser_Reglas(t *testing.T) {
	ctx := context.Background()
	store := newFakeAdminStore()
	svc := NewAdminService(store)

	cases := []struct {
		name   string
		actor  string
		target string
		role   *string
		status *string
		code   string
	}{
		{"sin cambios", "admin-1", "user-1", nil, sp("  "), utils.ErrInvalidAdminUpdate},
		{"rol inválido", "admin-1", "user-1", sp("superadmin"), nil, utils.ErrInvalidAdminUpdate},
		{"estado inválido", "admin-1", "user-1", nil, sp("banned"), utils.ErrInvalidAdminUpdate},
		{"a sí mismo", "admin-1", "admin-1", sp("user"), nil, utils.ErrAdminSelfChange},
		{"suspender admin", "admin-1", "admin-2", nil, sp("suspended"), utils.ErrCannotSuspendAdmin},
		{"promover y suspender", "admin-1", "user-1", sp("admin"), sp("suspended"), utils.ErrCannotSuspendAdmin},
		{"inexistente", "admin-1", "nadie", sp("admin"), nil, utils.ErrUserNotFound},
	}
	for _, tc := range cases {
		_, err := svc.UpdateUser(ctx, tc.actor, tc.target, tc.role, tc.status)
		var se *ServiceError
		if !errors.As(err, &se) || se.Code != tc.code {
			t.Errorf("%s: esperaba %s, got %v", tc.name, tc.code, err)
		}
	}
	if store.updateCalls != 0 {
		t.Fatalf("ningún caso inválido debe escribir, calls=%d", store.updateCalls)
	}

	// Casos válidos: suspender usuario, reactivarlo, promoverlo y degradar admin.
	if u, err := svc.UpdateUser(ctx, "admin-1", "user-1", nil, sp("suspended")); err != nil || u.Status != "suspended" {
		t.Fatalf("suspender: %+v %v", u, err)
	}
	if u, err := svc.UpdateUser(ctx, "admin-1", "user-1", sp("admin"), sp("active")); err != nil || u.PlatformRole != "admin" || u.Status != "active" {
		t.Fatalf("reactivar+promover: %+v %v", u, err)
	}
	if u, err := svc.UpdateUser(ctx, "admin-1", "admin-2", sp("user"), nil); err != nil || u.PlatformRole != "user" {
		t.Fatalf("degradar: %+v %v", u, err)
	}
}

func TestAdminListUsers_LimitesYFiltros(t *testing.T) {
	store := newFakeAdminStore()
	svc := NewAdminService(store)
	ctx := context.Background()

	page, err := svc.ListUsers(ctx, repository.AdminUserFilter{Limit: 0, Offset: -3})
	if err != nil || page.Limit != adminDefaultLimit || page.Offset != 0 {
		t.Fatalf("defaults: %+v %v", page, err)
	}
	if _, err := svc.ListUsers(ctx, repository.AdminUserFilter{Limit: 5000}); err != nil || store.lastFilter.Limit != adminMaxLimit {
		t.Fatalf("tope: %+v %v", store.lastFilter, err)
	}
	_, err = svc.ListUsers(ctx, repository.AdminUserFilter{Role: "root"})
	assertCode(t, err, utils.ErrInvalidAdminUpdate)
	_, err = svc.ListUsers(ctx, repository.AdminUserFilter{Status: "x"})
	assertCode(t, err, utils.ErrInvalidAdminUpdate)
	if page, err := svc.ListUsers(ctx, repository.AdminUserFilter{Status: " suspended ", Query: "ana"}); err != nil || page.Items == nil || store.lastFilter.Status != "suspended" {
		t.Fatalf("filtro: %+v %v", store.lastFilter, err)
	}
}

// --- Seed por PLATFORM_ADMIN_EMAILS en Login ------------------------------

type fakeSeeder struct {
	access *fakePlatformAccess
	uid    string
	calls  []string
}

func (f *fakeSeeder) PromoteAdminsByEmail(_ context.Context, emails []string) (int64, error) {
	f.calls = append(f.calls, emails...)
	f.access.admins[f.uid] = true
	return 1, nil
}

func TestLogin_CorreoConfiguradoQuedaAdminAunqueSeRegistreDespues(t *testing.T) {
	svc, access, _, uid := newPlatformAuth(t)
	seeder := &fakeSeeder{access: access, uid: uid}
	svc.SetPlatformAdminSeed(seeder, []string{" Admin@Example.INVALID ", "otro@example.invalid"})

	res, err := svc.Login(context.Background(), "admin@example.invalid", "Pass1234")
	if err != nil {
		t.Fatal(err)
	}
	if len(seeder.calls) != 1 || seeder.calls[0] != "admin@example.invalid" {
		t.Fatalf("seed calls = %v", seeder.calls)
	}
	if loginClaims(t, res.AccessToken)["platform_admin"] != true {
		t.Fatal("el correo configurado debe salir con platform_admin")
	}
}

func TestLogin_CorreoNoConfiguradoNoSePromueve(t *testing.T) {
	svc, access, _, uid := newPlatformAuth(t)
	seeder := &fakeSeeder{access: access, uid: uid}
	svc.SetPlatformAdminSeed(seeder, []string{"otro@example.invalid"})
	if _, err := svc.Login(context.Background(), "admin@example.invalid", "Pass1234"); err != nil {
		t.Fatal(err)
	}
	if len(seeder.calls) != 0 {
		t.Fatalf("no debía promover: %v", seeder.calls)
	}
	// Credenciales incorrectas nunca llegan al seed.
	svc.SetPlatformAdminSeed(seeder, []string{"admin@example.invalid"})
	if _, err := svc.Login(context.Background(), "admin@example.invalid", "Mala1234"); err == nil {
		t.Fatal("login con clave mala debía fallar")
	}
	if len(seeder.calls) != 0 {
		t.Fatalf("seed con credenciales malas: %v", seeder.calls)
	}
}
