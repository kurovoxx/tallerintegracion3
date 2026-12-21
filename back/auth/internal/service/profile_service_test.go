package service

import (
	"context"
	"strings"
	"testing"

	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/repository"
)

// mockProfileRepo es un mock en memoria para tests unitarios sin BD.
type mockProfileRepo struct {
	store map[string]*model.Profile
	// para inyectar error
	err error
}

func newMockRepo() *mockProfileRepo {
	return &mockProfileRepo{store: make(map[string]*model.Profile)}
}

func (m *mockProfileRepo) GetByUserID(ctx context.Context, userID string) (*model.Profile, error) {
	if m.err != nil {
		return nil, m.err
	}
	if p, ok := m.store[userID]; ok {
		// copiar para evitar mutación
		cp := *p
		return &cp, nil
	}
	return nil, nil
}

func (m *mockProfileRepo) GetPublicByPublicID(ctx context.Context, publicID string) (*model.PublicProfile, error) {
	if m.err != nil {
		return nil, m.err
	}
	if publicID == "" {
		return nil, nil
	}
	for _, p := range m.store {
		if p.PublicID != publicID {
			continue
		}
		// Copia TODOS los campos que el repositorio real carga, para que las
		// pruebas detecten cualquier filtración en el Service.
		return &model.PublicProfile{
			UserID:      p.UserID,
			PublicID:    p.PublicID,
			DisplayName: p.DisplayName,
			PhotoURL:    p.PhotoURL,
			Institution: p.Institution,
			Description: p.Description,
			Email:       p.Email,
			Phone:       p.Phone,
			Visibility:  p.Visibility,
		}, nil
	}
	return nil, nil
}

func (m *mockProfileRepo) Update(ctx context.Context, userID string, req repository.ProfileUpdateRequest) (*model.Profile, error) {
	if m.err != nil {
		return nil, m.err
	}
	p, ok := m.store[userID]
	if !ok {
		return nil, nil
	}
	// aplicar cambios parciales (igual que repo real)
	if req.DisplayName != nil {
		p.DisplayName = *req.DisplayName
	}
	if req.PhotoURL != nil {
		if *req.PhotoURL == "" {
			p.PhotoURL = nil
		} else {
			v := *req.PhotoURL
			p.PhotoURL = &v
		}
	}
	if req.PhotoThumbURL != nil {
		if *req.PhotoThumbURL == "" {
			p.PhotoThumbURL = nil
		} else {
			v := *req.PhotoThumbURL
			p.PhotoThumbURL = &v
		}
	}
	if req.Phone != nil {
		if *req.Phone == "" {
			p.Phone = nil
		} else {
			v := *req.Phone
			p.Phone = &v
		}
	}
	if req.Institution != nil {
		if *req.Institution == "" {
			p.Institution = nil
		} else {
			v := *req.Institution
			p.Institution = &v
		}
	}
	if req.Career != nil {
		if *req.Career == "" {
			p.Career = nil
		} else {
			v := *req.Career
			p.Career = &v
		}
	}
	if req.Description != nil {
		if *req.Description == "" {
			p.Description = nil
		} else {
			v := *req.Description
			p.Description = &v
		}
	}
	if req.Visibility != nil {
		p.Visibility = *req.Visibility
	}
	cp := *p
	return &cp, nil
}

func strPtr(s string) *string { return &s }

func TestProfileService_GetProfile_Existente(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{
		UserID:      uid,
		DisplayName: "Agustín Vega",
		PhotoURL:    strPtr("https://cdn.test/photo.jpg"),
		Phone:       strPtr("+56912345678"),
		Institution: strPtr("UCT"),
		Description: strPtr("Estudiante"),
		Visibility:  model.VisibilityPublic,
	}
	svc := NewProfileService(repo)
	p, err := svc.GetProfile(context.Background(), uid)
	if err != nil {
		t.Fatalf("esperado sin error, got %v", err)
	}
	if p.DisplayName != "Agustín Vega" || p.Visibility != "public" || *p.PhotoURL != "https://cdn.test/photo.jpg" || *p.Phone != "+56912345678" {
		t.Fatalf("perfil no coincide: %+v", p)
	}
}

func TestProfileService_GetProfile_Inexistente_404(t *testing.T) {
	repo := newMockRepo()
	svc := NewProfileService(repo)
	_, err := svc.GetProfile(context.Background(), "550e8400-e29b-41d4-a716-446655440099")
	if err == nil {
		t.Fatal("esperado error profile_not_found")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "profile_not_found" {
		t.Fatalf("esperado ServiceError profile_not_found, got %v", err)
	}
}

func TestProfileService_GetProfile_SinUserID_401(t *testing.T) {
	repo := newMockRepo()
	svc := NewProfileService(repo)
	_, err := svc.GetProfile(context.Background(), "   ")
	if err == nil {
		t.Fatal("esperado unauthorized")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "unauthorized" {
		t.Fatalf("esperado unauthorized, got %v", err)
	}
}

// assertProfileNotFound exige el mismo 404 genérico para perfiles privados de
// terceros e inexistentes, de modo que no se filtre su existencia.
func assertProfileNotFound(t *testing.T, err error) {
	t.Helper()
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "profile_not_found" {
		t.Fatalf("esperado ServiceError profile_not_found, got %v", err)
	}
}

func TestProfileService_UpdateProfile_Parcial_SoloDisplayName(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "Viejo", Visibility: "public"}
	svc := NewProfileService(repo)
	newName := "Nuevo Nombre"
	updated, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{DisplayName: &newName})
	if err != nil {
		t.Fatalf("unexpected error %v", err)
	}
	if updated.DisplayName != "Nuevo Nombre" || updated.Visibility != "public" {
		t.Fatalf("no se actualizó correctamente: %+v", updated)
	}
	// verificar que repo refleja cambio
	if repo.store[uid].DisplayName != "Nuevo Nombre" {
		t.Fatal("repositorio no actualizado")
	}
}

func TestProfileService_UpdateProfile_VariosCampos(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "private"}
	svc := NewProfileService(repo)
	req := repository.ProfileUpdateRequest{
		DisplayName: strPtr("B"),
		Phone:       strPtr("+569999"),
		Visibility:  strPtr("public"),
		PhotoURL:    strPtr("https://a.b/c.jpg"),
	}
	updated, err := svc.UpdateProfile(context.Background(), uid, req)
	if err != nil {
		t.Fatalf("err %v", err)
	}
	if updated.DisplayName != "B" || *updated.Phone != "+569999" || updated.Visibility != "public" || *updated.PhotoURL != "https://a.b/c.jpg" {
		t.Fatalf("varios campos no actualizados: %+v", updated)
	}
}

func TestProfileService_UpdateProfile_VisibilityInvalida_400(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public"}
	svc := NewProfileService(repo)
	invalid := "solo_yo"
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{Visibility: &invalid})
	if err == nil {
		t.Fatal("esperado invalid_visibility")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "invalid_visibility" {
		t.Fatalf("esperado invalid_visibility, got %v", err)
	}
}

func TestProfileService_UpdateProfile_BodyVacio_400(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public"}
	svc := NewProfileService(repo)
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{})
	if err == nil {
		t.Fatal("esperado bad_request por body vacío")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "bad_request" {
		t.Fatalf("esperado bad_request, got %v", err)
	}
}

func TestProfileService_UpdateProfile_DisplayNameVacio_400(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public"}
	svc := NewProfileService(repo)
	empty := "   "
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{DisplayName: &empty})
	if err == nil {
		t.Fatal("esperado invalid_display_name")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "invalid_display_name" {
		t.Fatalf("esperado invalid_display_name, got %v", err)
	}
	// verificar que no modificó
	if repo.store[uid].DisplayName != "A" {
		t.Fatal("perfil no debe modificarse en PATCH inválido")
	}
}

func TestProfileService_UpdateProfile_DisplayNameLargo_400(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public"}
	svc := NewProfileService(repo)
	largo := string(make([]byte, 101)) // 101 >100
	for i := range largo {
		largo = largo[:i] + "a" + largo[i+1:]
	}
	// generar string 101 a
	largo = ""
	for i := 0; i < 101; i++ {
		largo += "a"
	}
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{DisplayName: &largo})
	if err == nil {
		t.Fatal("esperado invalid_display_name por >100")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "invalid_display_name" {
		t.Fatalf("esperado invalid_display_name, got %v", err)
	}
	if repo.store[uid].DisplayName != "A" {
		t.Fatal("no debe modificar en PATCH inválido por longitud")
	}
}

func TestProfileService_UpdateProfile_PhotoURLLargo_400(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public", PhotoURL: strPtr("https://old.jpg")}
	svc := NewProfileService(repo)
	largo := ""
	for i := 0; i < 501; i++ {
		largo += "a"
	}
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{PhotoURL: &largo})
	if err == nil {
		t.Fatal("esperado invalid_photo_url por >500")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "invalid_photo_url" {
		t.Fatalf("esperado invalid_photo_url, got %v", err)
	}
	if *repo.store[uid].PhotoURL != "https://old.jpg" {
		t.Fatal("photo_url no debe modificarse en PATCH inválido")
	}
}

func TestProfileService_UpdateProfile_DataURLFotoValida(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public"}
	svc := NewProfileService(repo)
	photo := "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAAB"
	updated, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{PhotoURL: &photo})
	if err != nil {
		t.Fatalf("data URL de imagen no debe fallar: %v", err)
	}
	if updated.PhotoURL == nil || *updated.PhotoURL != photo {
		t.Fatalf("se esperaba foto %q, got %+v", photo, updated.PhotoURL)
	}
}

func TestProfileService_UpdateProfile_ThumbValida(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public"}
	svc := NewProfileService(repo)
	photo := "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAAB"
	thumb := "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAAC"
	updated, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{
		PhotoURL:      &photo,
		PhotoThumbURL: &thumb,
	})
	if err != nil {
		t.Fatalf("miniatura válida no debe fallar: %v", err)
	}
	if updated.PhotoThumbURL == nil || *updated.PhotoThumbURL != thumb {
		t.Fatalf("se esperaba miniatura %q, got %+v", thumb, updated.PhotoThumbURL)
	}
}

func TestProfileService_UpdateProfile_ThumbDemasiadoLarga_400(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public", PhotoThumbURL: strPtr("https://old-thumb.jpg")}
	svc := NewProfileService(repo)
	largo := "data:image/png;base64," + strings.Repeat("A", maxProfilePhotoThumbDataURLLen)
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{PhotoThumbURL: &largo})
	if err == nil {
		t.Fatal("esperado invalid_photo_thumb_url por data URL demasiado larga")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "invalid_photo_thumb_url" {
		t.Fatalf("esperado invalid_photo_thumb_url, got %v", err)
	}
	if *repo.store[uid].PhotoThumbURL != "https://old-thumb.jpg" {
		t.Fatal("photo_thumb_url no debe modificarse en PATCH inválido")
	}
}

func TestProfileService_UpdateProfile_FotoSinThumbLimpiaMiniatura(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{
		UserID:        uid,
		DisplayName:   "A",
		Visibility:    "public",
		PhotoURL:      strPtr("https://old.jpg"),
		PhotoThumbURL: strPtr("https://old-thumb.jpg"),
	}
	svc := NewProfileService(repo)
	photo := "https://new.jpg"
	updated, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{PhotoURL: &photo})
	if err != nil {
		t.Fatalf("err %v", err)
	}
	if updated.PhotoThumbURL != nil {
		t.Fatalf("miniatura vieja debe limpiarse, got %v", *updated.PhotoThumbURL)
	}
}

func TestProfileService_UpdateProfile_DataURLFotoDemasiadoLarga_400(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public", PhotoURL: strPtr("https://old.jpg")}
	svc := NewProfileService(repo)
	largo := "data:image/png;base64," + strings.Repeat("A", maxProfilePhotoDataURLLen)
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{PhotoURL: &largo})
	if err == nil {
		t.Fatal("esperado invalid_photo_url por data URL demasiado larga")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "invalid_photo_url" {
		t.Fatalf("esperado invalid_photo_url, got %v", err)
	}
	if *repo.store[uid].PhotoURL != "https://old.jpg" {
		t.Fatal("photo_url no debe modificarse en PATCH inválido")
	}
}

func TestProfileService_UpdateProfile_DataURLSinBase64_400(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public"}
	svc := NewProfileService(repo)
	photo := "data:image/png,no-es-base64"
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{PhotoURL: &photo})
	if err == nil {
		t.Fatal("esperado invalid_photo_url por data URL sin base64")
	}
}

func TestProfileService_UpdateProfile_PhoneLargo_400(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public", Phone: strPtr("+5691")}
	svc := NewProfileService(repo)
	largo := ""
	for i := 0; i < 31; i++ {
		largo += "1"
	}
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{Phone: &largo})
	if err == nil {
		t.Fatal("esperado invalid_phone por >30")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "invalid_phone" {
		t.Fatalf("esperado invalid_phone, got %v", err)
	}
	if *repo.store[uid].Phone != "+5691" {
		t.Fatal("phone no debe modificarse en PATCH inválido")
	}
}

func TestProfileService_UpdateProfile_InstitutionLargo_400(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public", Institution: strPtr("UCT")}
	svc := NewProfileService(repo)
	largo := ""
	for i := 0; i < 201; i++ {
		largo += "a"
	}
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{Institution: &largo})
	if err == nil {
		t.Fatal("esperado invalid_institution por >200")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "invalid_institution" {
		t.Fatalf("esperado invalid_institution, got %v", err)
	}
	if *repo.store[uid].Institution != "UCT" {
		t.Fatal("institution no debe modificarse en PATCH inválido")
	}
}

func TestProfileService_UpdateProfile_Career(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public"}
	svc := NewProfileService(repo)
	career := "  Ingeniería Civil Informática  "
	updated, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{Career: &career})
	if err != nil {
		t.Fatalf("career válida no debe fallar, got %v", err)
	}
	if updated.Career == nil || *updated.Career != "Ingeniería Civil Informática" {
		t.Fatalf("career esperada, got %v", updated.Career)
	}
	// career vacía/espacios se persiste NULL (borrar)
	empty := "   "
	updated, err = svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{Career: &empty})
	if err != nil {
		t.Fatalf("career vacía no debe fallar, got %v", err)
	}
	if updated.Career != nil {
		t.Fatalf("career vacía debe ser NULL, got %q", *updated.Career)
	}
}

func TestProfileService_UpdateProfile_CareerLargo_400(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public", Career: strPtr("Ingeniería Civil Informática")}
	svc := NewProfileService(repo)
	largo := strings.Repeat("a", 201)
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{Career: &largo})
	if err == nil {
		t.Fatal("esperado invalid_career por >200")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "invalid_career" {
		t.Fatalf("esperado invalid_career, got %v", err)
	}
	if repo.store[uid].Career == nil || *repo.store[uid].Career != "Ingeniería Civil Informática" {
		t.Fatal("career no debe modificarse en PATCH inválido")
	}
}

func TestProfileService_UpdateProfile_InvalidoNoModificaParcial(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public", Phone: strPtr("+5691"), PhotoURL: strPtr("https://old.jpg")}
	svc := NewProfileService(repo)
	// intentar PATCH con display_name válido + visibility inválida → debe fallar completo
	validName := "B"
	invalidVis := "bad"
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{DisplayName: &validName, Visibility: &invalidVis})
	if err == nil {
		t.Fatal("esperado error por visibility inválida")
	}
	// verificar que NINGÚN campo se modificó (atomicidad de validación)
	if repo.store[uid].DisplayName != "A" || *repo.store[uid].Phone != "+5691" || *repo.store[uid].PhotoURL != "https://old.jpg" {
		t.Fatal("PATCH inválido no debe modificar parcialmente el perfil")
	}
}

func TestProfileService_UpdateProfile_EmptyOptionalToNull(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public", PhotoURL: strPtr("https://old.jpg"), Phone: strPtr("+5691"), Institution: strPtr("UCT"), Description: strPtr("desc")}
	svc := NewProfileService(repo)
	empty := ""
	// photo_url "" → NULL, display_name omitido
	updated, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{PhotoURL: &empty})
	if err != nil {
		t.Fatalf("err %v", err)
	}
	if updated.PhotoURL != nil {
		t.Fatalf("photo_url \"\" debe guardarse como NULL, got %v", *updated.PhotoURL)
	}
	if *updated.Phone != "+5691" {
		t.Fatal("phone omitido no debe borrarse")
	}
	if updated.DisplayName != "A" {
		t.Fatal("display_name omitido no debe cambiar")
	}
	// phone "" también → NULL
	empty2 := "   "
	updated2, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{Phone: &empty2})
	if err != nil {
		t.Fatalf("err %v", err)
	}
	if updated2.Phone != nil {
		t.Fatalf("phone \"   \" debe ser NULL")
	}
}

func TestProfileService_UpdateProfile_DescriptionSinLimite(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, DisplayName: "A", Visibility: "public"}
	svc := NewProfileService(repo)
	// description text sin límite: 5000 chars debe ser válido
	largo := ""
	for i := 0; i < 5000; i++ {
		largo += "a"
	}
	updated, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{Description: &largo})
	if err != nil {
		t.Fatalf("description larga no debe fallar, got %v", err)
	}
	if *updated.Description != largo {
		t.Fatal("description no guardada correctamente")
	}
}

func TestProfileService_UpdateProfile_PerfilInexistente_404(t *testing.T) {
	repo := newMockRepo()
	svc := NewProfileService(repo)
	uid := "550e8400-e29b-41d4-a716-446655440099"
	_, err := svc.UpdateProfile(context.Background(), uid, repository.ProfileUpdateRequest{DisplayName: strPtr("X")})
	if err == nil {
		t.Fatal("esperado profile_not_found")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "profile_not_found" {
		t.Fatalf("esperado profile_not_found, got %v", err)
	}
}

func TestProfileService_UpdateProfile_NoPermiteOtroUserID(t *testing.T) {
	// La autorización se basa en el userID pasado al Service (inyectado por middleware).
	// Si el handler ignora user_id del body, el Service nunca ve otro ID.
	// Aquí verificamos que actualizar con uid A no afecta uid B.
	repo := newMockRepo()
	uidA := "550e8400-e29b-41d4-a716-446655440001"
	uidB := "550e8400-e29b-41d4-a716-446655440002"
	repo.store[uidA] = &model.Profile{UserID: uidA, DisplayName: "A", Visibility: "public"}
	repo.store[uidB] = &model.Profile{UserID: uidB, DisplayName: "B", Visibility: "private"}
	svc := NewProfileService(repo)
	updated, err := svc.UpdateProfile(context.Background(), uidA, repository.ProfileUpdateRequest{DisplayName: strPtr("A2")})
	if err != nil {
		t.Fatalf("err %v", err)
	}
	if updated.UserID != uidA || updated.DisplayName != "A2" {
		t.Fatalf("uid incorrecto: %+v", updated)
	}
	if repo.store[uidB].DisplayName != "B" {
		t.Fatal("perfil de otro usuario fue modificado, viola aislamiento")
	}
}

func TestProfileService_UpdateProfile_SinAuth_401(t *testing.T) {
	repo := newMockRepo()
	svc := NewProfileService(repo)
	_, err := svc.UpdateProfile(context.Background(), "", repository.ProfileUpdateRequest{DisplayName: strPtr("X")})
	if err == nil {
		t.Fatal("esperado unauthorized sin user_id")
	}
	se, ok := err.(*ServiceError)
	if !ok || se.Code != "unauthorized" {
		t.Fatalf("esperado unauthorized, got %v", err)
	}
}

// --- H-05: perfil público por public_id ---

func TestProfileService_GetPublicProfileByPublicID_NormalizaYResuelve(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{
		UserID:      uid,
		PublicID:    "a8kp92mqwx7r",
		DisplayName: "Agustín",
		Visibility:  model.VisibilityPublic,
	}
	svc := NewProfileService(repo)
	p, err := svc.GetPublicProfileByPublicID(context.Background(), "550e8400-e29b-41d4-a716-446655440002", "  A8KP92MQWX7R  ")
	if err != nil {
		t.Fatalf("esperado sin error, got %v", err)
	}
	if p.PublicID != "a8kp92mqwx7r" || p.UserID != uid {
		t.Fatalf("perfil resuelto incorrecto: %+v", p)
	}
}

func TestProfileService_GetPublicProfileByPublicID_PrivadoDueno_200(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{UserID: uid, PublicID: "a8kp92mqwx7r", DisplayName: "Dueño", Visibility: model.VisibilityPrivate}
	svc := NewProfileService(repo)
	p, err := svc.GetPublicProfileByPublicID(context.Background(), uid, "a8kp92mqwx7r")
	if err != nil {
		t.Fatalf("el dueño debe ver su perfil privado: %v", err)
	}
	if p.PublicID != "a8kp92mqwx7r" {
		t.Fatalf("public_id = %q", p.PublicID)
	}
}

// --- Privacidad del perfil consultado por código (mejoras de perfiles) ---

func privacyStrPtr(s string) *string { return &s }

// fullProfile tiene todos los campos que un dueño puede publicar.
func fullProfile(uid, visibility string) *model.Profile {
	return &model.Profile{
		UserID:      uid,
		PublicID:    "a8kp92mqwx7r",
		DisplayName: "Ana",
		PhotoURL:    privacyStrPtr("data:image/png;base64,iVBORw0KGgo="),
		Institution: privacyStrPtr("UCT"),
		Description: privacyStrPtr("Descripción"),
		Email:       privacyStrPtr("ana@test.invalid"),
		Phone:       privacyStrPtr("+56912345678"),
		Visibility:  visibility,
	}
}

func assertOnlyNameAndPhoto(t *testing.T, p *model.PublicProfile) {
	t.Helper()
	if p.Institution != nil || p.Description != nil || p.Email != nil || p.Phone != nil {
		t.Fatalf("un perfil privado ajeno solo expone nombre y foto: %+v", p)
	}
	if p.DisplayName == "" || p.Visibility != model.VisibilityPrivate {
		t.Fatalf("nombre/visibilidad incorrectos: %+v", p)
	}
}

func TestProfileService_PerfilPublico_TodosLosCampos(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = fullProfile(uid, model.VisibilityPublic)
	svc := NewProfileService(repo)
	p, err := svc.GetPublicProfileByPublicID(context.Background(), "550e8400-e29b-41d4-a716-446655440002", "a8kp92mqwx7r")
	if err != nil {
		t.Fatal(err)
	}
	if p.PhotoURL == nil || p.Institution == nil || *p.Description != "Descripción" ||
		*p.Email != "ana@test.invalid" || *p.Phone != "+56912345678" {
		t.Fatalf("un perfil público debe exponer todos los campos: %+v", p)
	}
}

// Privado ajeno: solo nombre y foto, aunque el repositorio cargue el resto.
func TestProfileService_PerfilPrivadoAjeno_SoloNombreYFoto(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = fullProfile(uid, model.VisibilityPrivate)
	svc := NewProfileService(repo)
	p, err := svc.GetPublicProfileByPublicID(context.Background(), "550e8400-e29b-41d4-a716-446655440002", "a8kp92mqwx7r")
	if err != nil {
		t.Fatal(err)
	}
	assertOnlyNameAndPhoto(t, p)
	if p.PhotoURL == nil {
		t.Fatalf("la foto subida en la app sí se muestra en un perfil privado: %+v", p)
	}
}

// Cualquier visibilidad distinta de "public" (vacía, desconocida o con
// mayúsculas) se trata como privada para terceros.
func TestProfileService_VisibilidadDesconocida_EsPrivada(t *testing.T) {
	for _, vis := range []string{"", "friends", "PUBLIC", " public"} {
		repo := newMockRepo()
		uid := "550e8400-e29b-41d4-a716-446655440001"
		repo.store[uid] = fullProfile(uid, vis)
		svc := NewProfileService(repo)
		p, err := svc.GetPublicProfileByPublicID(context.Background(), "550e8400-e29b-41d4-a716-446655440002", "a8kp92mqwx7r")
		if err != nil {
			t.Fatalf("%q: %v", vis, err)
		}
		assertOnlyNameAndPhoto(t, p)
	}
}

// Privado con foto remota: ni la foto se entrega (solo data URL de la app).
func TestProfileService_PerfilPrivado_FotoRemotaOmitida(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	prof := fullProfile(uid, model.VisibilityPrivate)
	prof.PhotoURL = privacyStrPtr("https://tracker.example/foto.png")
	repo.store[uid] = prof
	svc := NewProfileService(repo)
	p, err := svc.GetPublicProfileByPublicID(context.Background(), "550e8400-e29b-41d4-a716-446655440002", "a8kp92mqwx7r")
	if err != nil {
		t.Fatal(err)
	}
	assertOnlyNameAndPhoto(t, p)
	if p.PhotoURL != nil {
		t.Fatalf("una foto remota nunca se entrega: %v", *p.PhotoURL)
	}
}

// Campos opcionales nulos o en blanco de un perfil público se omiten (nil),
// nunca se devuelven como "" ni con espacios.
func TestProfileService_PerfilPublico_OpcionalesNulosOBlancos(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = &model.Profile{
		UserID:      uid,
		PublicID:    "a8kp92mqwx7r",
		DisplayName: "Ana",
		Institution: nil,
		Description: privacyStrPtr("   "),
		Email:       privacyStrPtr(""),
		Phone:       privacyStrPtr("  +569 1234  "),
		Visibility:  model.VisibilityPublic,
	}
	svc := NewProfileService(repo)
	p, err := svc.GetPublicProfileByPublicID(context.Background(), "550e8400-e29b-41d4-a716-446655440002", "a8kp92mqwx7r")
	if err != nil {
		t.Fatal(err)
	}
	if p.Institution != nil || p.Description != nil || p.Email != nil || p.PhotoURL != nil {
		t.Fatalf("los vacíos deben omitirse: %+v", p)
	}
	if p.Phone == nil || *p.Phone != "+569 1234" {
		t.Fatalf("teléfono recortado esperado: %v", p.Phone)
	}
}

// El dueño de un perfil privado ve todos sus datos.
func TestProfileService_PerfilPrivadoPropio_Completo(t *testing.T) {
	repo := newMockRepo()
	uid := "550e8400-e29b-41d4-a716-446655440001"
	repo.store[uid] = fullProfile(uid, model.VisibilityPrivate)
	svc := NewProfileService(repo)
	p, err := svc.GetPublicProfileByPublicID(context.Background(), uid, "a8kp92mqwx7r")
	if err != nil {
		t.Fatal(err)
	}
	if p.Email == nil || p.Phone == nil || p.Description == nil || p.Institution == nil {
		t.Fatalf("el dueño debe ver todos sus datos: %+v", p)
	}
}
