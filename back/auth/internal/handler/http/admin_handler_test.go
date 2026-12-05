package http

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/service"
)

const (
	adminUID   = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
	normalUID  = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
	suspendUID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
)

// adminFake implementa PlatformAdminChecker y service.AdminStore.
type adminFake struct {
	users map[string]*model.AdminUser
}

func newAdminFake() *adminFake {
	return &adminFake{users: map[string]*model.AdminUser{
		adminUID:   {ID: adminUID, Email: "admin@x.cl", PlatformRole: "admin", Status: "active"},
		normalUID:  {ID: normalUID, Email: "ana@x.cl", PlatformRole: "user", Status: "active"},
		suspendUID: {ID: suspendUID, Email: "sus@x.cl", PlatformRole: "admin", Status: "suspended"},
	}}
}

func (f *adminFake) PlatformAccess(_ context.Context, id string) (bool, bool, error) {
	u, ok := f.users[id]
	if !ok {
		return false, false, nil
	}
	return u.PlatformRole == "admin", u.Status == "suspended", nil
}

func (f *adminFake) Overview(context.Context) (*model.AdminOverview, error) {
	n := 3
	return &model.AdminOverview{
		Users:    model.AdminUserStats{Total: 3, Admins: 2, Suspended: 1},
		Platform: model.AdminPlatformStats{Subjects: &n},
	}, nil
}

func (f *adminFake) ListUsers(_ context.Context, _ repository.AdminUserFilter) ([]model.AdminUser, int, error) {
	out := []model.AdminUser{}
	for _, u := range f.users {
		out = append(out, *u)
	}
	return out, len(out), nil
}

func (f *adminFake) GetUser(_ context.Context, id string) (*model.AdminUser, error) {
	u, ok := f.users[id]
	if !ok {
		return nil, repository.ErrAdminUserNotFound
	}
	cp := *u
	return &cp, nil
}

func (f *adminFake) UpdateUser(_ context.Context, id string, role, status *string) (*model.AdminUser, error) {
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

func (f *adminFake) ListPublicNotes(context.Context, string, int) ([]model.AdminPublicNote, error) {
	return []model.AdminPublicNote{{ID: "n1", Title: "Apunte"}}, nil
}

func (f *adminFake) ListGroups(context.Context, string, int) ([]model.AdminGroup, error) {
	return []model.AdminGroup{}, nil
}

func newAdminEngine(t *testing.T) (*gin.Engine, *service.JWTService, *adminFake) {
	t.Helper()
	gin.SetMode(gin.TestMode)
	jwtSvc, err := service.NuevoJWTService(service.ConfiguracionJWT{
		ClaveSecreta: []byte("admin-test-secret-32-chars-long!"),
		Issuer:       "apuntes-auth",
		Audience:     "apuntes-client",
		Duracion:     time.Minute,
	})
	if err != nil {
		t.Fatal(err)
	}
	fake := newAdminFake()
	r := gin.New()
	g := r.Group("")
	g.Use(middleware.NewAuthMiddleware(jwtSvc).RequireAuth(), middleware.RequirePlatformAdmin(fake))
	NewAdminHandler(service.NewAdminService(fake)).RegisterRoutes(g)
	return r, jwtSvc, fake
}

func adminDo(t *testing.T, r *gin.Engine, jwtSvc *service.JWTService, uid, method, path, body string, claimAdmin bool) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, path, bytes.NewBufferString(body))
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	if uid != "" {
		tok, err := jwtSvc.GenerarAccessToken(service.UsuarioAutenticado{ID: uid, PlatformAdmin: claimAdmin})
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Authorization", "Bearer "+tok.AccessToken)
	}
	w := httptest.NewRecorder()
	r.ServeHTTP(w, req)
	return w
}

func adminErrorCode(t *testing.T, w *httptest.ResponseRecorder) string {
	t.Helper()
	var body struct {
		Error struct {
			Code string `json:"code"`
		} `json:"error"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &body)
	return body.Error.Code
}

func TestAdminRoutes_AccesoSoloAdminVigente(t *testing.T) {
	r, jwtSvc, _ := newAdminEngine(t)

	if w := adminDo(t, r, jwtSvc, "", "GET", "/admin/overview", "", false); w.Code != http.StatusUnauthorized {
		t.Fatalf("sin token = %d", w.Code)
	}
	// Un claim platform_admin falsificado/antiguo no basta: manda la BD.
	w := adminDo(t, r, jwtSvc, normalUID, "GET", "/admin/overview", "", true)
	if w.Code != http.StatusForbidden || adminErrorCode(t, w) != "platform_admin_required" {
		t.Fatalf("usuario normal = %d %s", w.Code, w.Body.String())
	}
	if w := adminDo(t, r, jwtSvc, suspendUID, "GET", "/admin/users", "", true); w.Code != http.StatusForbidden {
		t.Fatalf("admin suspendido = %d", w.Code)
	}
	w = adminDo(t, r, jwtSvc, adminUID, "GET", "/admin/overview", "", false)
	if w.Code != http.StatusOK {
		t.Fatalf("admin = %d %s", w.Code, w.Body.String())
	}
	var ov map[string]map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &ov)
	if ov["users"]["total"].(float64) != 3 || ov["platform"]["subjects"].(float64) != 3 || ov["platform"]["notes"] != nil {
		t.Fatalf("overview = %s", w.Body.String())
	}
}

func TestAdminRoutes_GestionUsuarios(t *testing.T) {
	r, jwtSvc, fake := newAdminEngine(t)

	w := adminDo(t, r, jwtSvc, adminUID, "GET", "/admin/users?q=ana&limit=10", "", true)
	if w.Code != http.StatusOK {
		t.Fatalf("list = %d", w.Code)
	}
	var page model.AdminUsersPage
	_ = json.Unmarshal(w.Body.Bytes(), &page)
	if page.Total != 3 || page.Limit != 10 {
		t.Fatalf("page = %+v", page)
	}

	w = adminDo(t, r, jwtSvc, adminUID, "PATCH", "/admin/users/"+normalUID, `{"status":"suspended"}`, true)
	if w.Code != http.StatusOK || fake.users[normalUID].Status != "suspended" {
		t.Fatalf("suspender = %d %s", w.Code, w.Body.String())
	}
	w = adminDo(t, r, jwtSvc, adminUID, "PATCH", "/admin/users/"+adminUID, `{"platform_role":"user"}`, true)
	if w.Code != http.StatusConflict || adminErrorCode(t, w) != "admin_self_change" {
		t.Fatalf("auto-degradarse = %d %s", w.Code, w.Body.String())
	}
	w = adminDo(t, r, jwtSvc, adminUID, "PATCH", "/admin/users/"+normalUID, `{"platform_role":"root"}`, true)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("rol inválido = %d", w.Code)
	}
	w = adminDo(t, r, jwtSvc, adminUID, "PATCH", "/admin/users/no-es-uuid", `{"status":"active"}`, true)
	if w.Code != http.StatusNotFound {
		t.Fatalf("id inválido = %d", w.Code)
	}
	w = adminDo(t, r, jwtSvc, adminUID, "PATCH", "/admin/users/dddddddd-dddd-4ddd-8ddd-dddddddddddd", `{"status":"active"}`, true)
	if w.Code != http.StatusNotFound {
		t.Fatalf("inexistente = %d", w.Code)
	}
}

func TestAdminRoutes_RecursosSoloLectura(t *testing.T) {
	r, jwtSvc, _ := newAdminEngine(t)
	for _, path := range []string{"/admin/resources/notes?q=x", "/admin/resources/groups"} {
		w := adminDo(t, r, jwtSvc, adminUID, "GET", path, "", true)
		if w.Code != http.StatusOK {
			t.Fatalf("%s = %d", path, w.Code)
		}
		var body map[string][]any
		_ = json.Unmarshal(w.Body.Bytes(), &body)
		if body["items"] == nil {
			t.Fatalf("%s sin items: %s", path, w.Body.String())
		}
	}
}
