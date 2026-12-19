package http

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/drive"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/service"
)

func init() { gin.SetMode(gin.TestMode) }

const testSecret = "test-jwt-secret-notes-handler"
const testIssuer = "apuntes-auth"
const testAudience = "apuntes-client"

func genToken(userID, role string) string {
	claims := middleware.ClaimsPersonalizadas{
		UserID: userID,
		Role:   role,
		RegisteredClaims: jwt.RegisteredClaims{
			Issuer:    testIssuer,
			Audience:  jwt.ClaimStrings{testAudience},
			IssuedAt:  jwt.NewNumericDate(time.Now()),
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(time.Hour)),
		},
	}
	tok := jwt.NewWithClaims(jwt.SigningMethodHS256, claims)
	s, _ := tok.SignedString([]byte(testSecret))
	return s
}

func setupRouter() (*gin.Engine, *service.NoteService, *drive.MockClient, *service.MemorySocialResolver) {
	driveMock := drive.NewMockClient()
	noteStore := service.NewMemoryNoteStore()
	attStore := service.NewMemoryAttachmentStore()
	savedStore := service.NewMemorySavedStore()
	likeStore := service.NewMemoryLikeStore()
	likeStore.SetNoteStore(noteStore)
	sharedStore := service.NewMemorySharedStore()
	social := service.NewMemorySocialResolver()
	svc := service.NewNoteService(noteStore, attStore, savedStore, likeStore, sharedStore, driveMock, social)
	validator := &middleware.SimpleHS256Validator{Secret: []byte(testSecret), Issuer: testIssuer, Audience: testAudience}
	authMw := middleware.NewAuthMiddleware(validator)
	h := NewNoteHandler(svc)
	r := gin.New()
	prot := r.Group("")
	prot.Use(authMw.RequireAuth())
	{
		prot.POST("/notes", h.Create)
		prot.GET("/notes/me", h.ListMy)
		prot.POST("/notes/unshare-all", h.UnshareAll)
		prot.POST("/notes/reconcile", h.Reconcile)
		prot.POST("/notes/upload", h.UploadFile)
		prot.GET("/notes/:id/access", h.GetAccess)
		prot.POST("/notes/:id/attachments", h.UploadAttachment)
		prot.GET("/notes/:id/attachments/:attachmentId/content", h.AttachmentContent)
		prot.DELETE("/notes/:id/attachments/:attachmentId", h.DeleteAttachment)
		prot.POST("/notes/:id/save", h.Save)
		prot.POST("/notes/:id/copy", h.Copy)
		prot.POST("/notes/:id/like", h.Like)
		prot.DELETE("/notes/:id/like", h.Unlike)
		prot.POST("/notes/:id/share", h.Share)
		prot.PATCH("/notes/:id", h.Patch)
		prot.DELETE("/notes/:id", h.Delete)
		prot.GET("/notes/:id", h.Get)
		prot.DELETE("/notes/shared/:sharedNoteId", h.Unshare)
		prot.GET("/groups/:id/notes", h.ListGroupNotes)
	}
	noStore := r.Group("")
	noStore.Use(middleware.PrivateNoStore(), authMw.RequireAuth())
	noStore.GET("/public-users/:public_id/notes", h.ListPublicByPublicID)
	return r, svc, driveMock, social
}

func TestHandlerCreateSuccess(t *testing.T) {
	r, _, _, _ := setupRouter()
	userID := uuid.NewString()
	token := genToken(userID, "student")
	body := `{"title":"Mi apunte handler","visibility":"private"}`
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(body))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w, req)
	if w.Code != http.StatusCreated {
		t.Fatalf("expected 201, got %d body %s", w.Code, w.Body.String())
	}
	var resp map[string]string
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("invalid json: %v", err)
	}
	if resp["note_id"] == "" {
		t.Fatal("note_id vacío")
	}
}

func TestHandlerCreateValidation400(t *testing.T) {
	r, _, _, _ := setupRouter()
	userID := uuid.NewString()
	token := genToken(userID, "student")
	cases := []struct {
		body string
	}{
		{`{"title":"","visibility":"private"}`},
		{`{"title":"ok","visibility":"invalid"}`},
		{`{"visibility":"private"}`},
	}
	for i, tc := range cases {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(tc.body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+token)
		r.ServeHTTP(w, req)
		if w.Code != http.StatusBadRequest {
			t.Fatalf("case %d expected 400 got %d body %s", i, w.Code, w.Body.String())
		}
	}
}

func TestHandlerCreateUnauthorized401(t *testing.T) {
	r, _, _, _ := setupRouter()
	body := `{"title":"x","visibility":"private"}`
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(body))
	req.Header.Set("Content-Type", "application/json")
	// sin Authorization
	r.ServeHTTP(w, req)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 without token, got %d", w.Code)
	}
}

func TestHandlerGetNotFound404(t *testing.T) {
	r, _, _, _ := setupRouter()
	userID := uuid.NewString()
	token := genToken(userID, "student")
	fakeID := uuid.NewString()
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/notes/"+fakeID, nil)
	req.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w, req)
	if w.Code != http.StatusNotFound {
		t.Fatalf("expected 404, got %d body %s", w.Code, w.Body.String())
	}
}

func TestHandlerGetWithDriveResilienceAlternative(t *testing.T) {
	// Test más directo usando service layer y handler combinados
	r := gin.New()
	driveMock := drive.NewMockClient()
	noteStore := service.NewMemoryNoteStore()
	attStore := service.NewMemoryAttachmentStore()
	savedStore := service.NewMemorySavedStore()
	likeStore := service.NewMemoryLikeStore()
	likeStore.SetNoteStore(noteStore)
	sharedStore := service.NewMemorySharedStore()
	social := service.NewMemorySocialResolver()
	svc := service.NewNoteService(noteStore, attStore, savedStore, likeStore, sharedStore, driveMock, social)
	validator := &middleware.SimpleHS256Validator{Secret: []byte(testSecret), Issuer: testIssuer, Audience: testAudience}
	authMw := middleware.NewAuthMiddleware(validator)
	h := NewNoteHandler(svc)
	r.Use(authMw.RequireAuth())
	r.GET("/notes/:id", h.Get)
	r.POST("/notes", h.Create)

	author := uuid.NewString()
	token := genToken(author, "student")
	// crear
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"T","visibility":"public","content":"c"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w, req)
	if w.Code != 201 {
		t.Fatalf("create %d %s", w.Code, w.Body.String())
	}
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	noteID := cre["note_id"]
	// obtener fileID via store directo
	n, _ := noteStore.GetByID(req.Context(), noteID) // need background
	// use background context
	_ = n
	// get fileID from noteStore with background
	// Note: GetByID no necesita context específico
	// Try with background
	note, _ := noteStore.GetByID(nilContext(), noteID)
	if note == nil || note.ExternalFileID == nil {
		t.Fatalf("note externalFileID nil")
	}
	fileID := *note.ExternalFileID
	driveMock.InjectGetError(fileID, &drive.DriveError{Code: 404, Message: "Nota no disponible en almacenamiento remoto"})
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodGet, "/notes/"+noteID, nil)
	req2.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w2, req2)
	if w2.Code != 404 {
		t.Fatalf("expected 404, got %d %s", w2.Code, w2.Body.String())
	}
}

func nilContext() context.Context { return context.Background() }

func TestHandlerPrivateAccessNotFound(t *testing.T) {
	r, _, _, social := setupRouter()
	author := uuid.NewString()
	other := uuid.NewString()
	groupID := uuid.NewString()
	social.AddAdmin(author, groupID)
	authorToken := genToken(author, "student")
	otherToken := genToken(other, "student")
	// crear privada
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"Priv","visibility":"private"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+authorToken)
	r.ServeHTTP(w, req)
	if w.Code != 201 {
		t.Fatalf("create %d %s", w.Code, w.Body.String())
	}
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	noteID := cre["note_id"]
	// other intenta leer: 404 zero-knowledge (no 403, que revelaría existencia)
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodGet, "/notes/"+noteID, nil)
	req2.Header.Set("Authorization", "Bearer "+otherToken)
	r.ServeHTTP(w2, req2)
	if w2.Code != http.StatusNotFound {
		t.Fatalf("expected 404, got %d %s", w2.Code, w2.Body.String())
	}
	// other intenta editar
	w3 := httptest.NewRecorder()
	req3 := httptest.NewRequest(http.MethodPatch, "/notes/"+noteID, bytes.NewBufferString(`{"title":"hack"}`))
	req3.Header.Set("Content-Type", "application/json")
	req3.Header.Set("Authorization", "Bearer "+otherToken)
	r.ServeHTTP(w3, req3)
	if w3.Code != http.StatusNotFound {
		t.Fatalf("expected 404 on patch (obfuscated), got %d %s", w3.Code, w3.Body.String())
	}
}

func TestHandlerLikeAndCopy(t *testing.T) {
	r, _, _, _ := setupRouter()
	author := uuid.NewString()
	other := uuid.NewString()
	authorTok := genToken(author, "student")
	otherTok := genToken(other, "student")
	// crear public
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"Likeable","visibility":"public","content":"data"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+authorTok)
	r.ServeHTTP(w, req)
	if w.Code != 201 {
		t.Fatalf("create %d %s", w.Code, w.Body.String())
	}
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	noteID := cre["note_id"]
	// like
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodPost, "/notes/"+noteID+"/like", nil)
	req2.Header.Set("Authorization", "Bearer "+otherTok)
	r.ServeHTTP(w2, req2)
	if w2.Code != http.StatusCreated {
		t.Fatalf("like expected 201 got %d %s", w2.Code, w2.Body.String())
	}
	// duplicate like 409
	w3 := httptest.NewRecorder()
	req3 := httptest.NewRequest(http.MethodPost, "/notes/"+noteID+"/like", nil)
	req3.Header.Set("Authorization", "Bearer "+otherTok)
	r.ServeHTTP(w3, req3)
	if w3.Code != http.StatusConflict {
		t.Fatalf("duplicate like expected 409 got %d %s", w3.Code, w3.Body.String())
	}
	// unlike
	w4 := httptest.NewRecorder()
	req4 := httptest.NewRequest(http.MethodDelete, "/notes/"+noteID+"/like", nil)
	req4.Header.Set("Authorization", "Bearer "+otherTok)
	r.ServeHTTP(w4, req4)
	if w4.Code != http.StatusNoContent {
		t.Fatalf("unlike expected 204 got %d %s", w4.Code, w4.Body.String())
	}
	// copy
	w5 := httptest.NewRecorder()
	req5 := httptest.NewRequest(http.MethodPost, "/notes/"+noteID+"/copy", nil)
	req5.Header.Set("Authorization", "Bearer "+otherTok)
	r.ServeHTTP(w5, req5)
	if w5.Code != http.StatusCreated {
		t.Fatalf("copy expected 201 got %d %s", w5.Code, w5.Body.String())
	}
	var copyResp map[string]string
	json.Unmarshal(w5.Body.Bytes(), &copyResp)
	if copyResp["note_id"] == "" {
		t.Fatal("copy note_id vacío")
	}
	if copyResp["forked_from_note_id"] != noteID {
		t.Fatalf("forked_from mismatch")
	}
}

func TestHandlerSaveConflict(t *testing.T) {
	r, _, _, _ := setupRouter()
	author := uuid.NewString()
	saver := uuid.NewString()
	at := genToken(author, "student")
	st := genToken(saver, "student")
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"SaveTest","visibility":"public"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w, req)
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nid := cre["note_id"]
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodPost, "/notes/"+nid+"/save", nil)
	req2.Header.Set("Authorization", "Bearer "+st)
	r.ServeHTTP(w2, req2)
	if w2.Code != 201 {
		t.Fatalf("save 201 got %d %s", w2.Code, w2.Body.String())
	}
	w3 := httptest.NewRecorder()
	req3 := httptest.NewRequest(http.MethodPost, "/notes/"+nid+"/save", nil)
	req3.Header.Set("Authorization", "Bearer "+st)
	r.ServeHTTP(w3, req3)
	if w3.Code != 409 {
		t.Fatalf("duplicate save 409 got %d %s", w3.Code, w3.Body.String())
	}
}

func TestHandlerAttachment(t *testing.T) {
	r, _, _, _ := setupRouter()
	userID := uuid.NewString()
	token := genToken(userID, "student")
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"AttTest","visibility":"private"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w, req)
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nid := cre["note_id"]
	// upload attachment multipart
	body := &bytes.Buffer{}
	writer := multipart.NewWriter(body)
	part, _ := writer.CreateFormFile("file", "test.png")
	part.Write(testPNGBytes)
	writer.Close()
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodPost, "/notes/"+nid+"/attachments", body)
	req2.Header.Set("Content-Type", writer.FormDataContentType())
	req2.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w2, req2)
	if w2.Code != 201 {
		t.Fatalf("upload expected 201 got %d %s", w2.Code, w2.Body.String())
	}
	var attResp map[string]interface{}
	json.Unmarshal(w2.Body.Bytes(), &attResp)
	attID, _ := attResp["attachment_id"].(string)
	if attID == "" {
		t.Fatal("attachment_id vacío")
	}
	// delete
	w3 := httptest.NewRecorder()
	req3 := httptest.NewRequest(http.MethodDelete, "/notes/"+nid+"/attachments/"+attID, nil)
	req3.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w3, req3)
	if w3.Code != 204 {
		t.Fatalf("delete att 204 got %d %s", w3.Code, w3.Body.String())
	}
}

func TestHandlerShareAndGroupNotes(t *testing.T) {
	r, _, _, social := setupRouter()
	author := uuid.NewString()
	member := uuid.NewString()
	groupID := uuid.NewString()
	social.AddAdmin(author, groupID)
	social.AddMember(member, groupID)
	at := genToken(author, "student")
	mt := genToken(member, "student")
	// create private
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"ShareHandler","visibility":"private"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w, req)
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nid := cre["note_id"]
	// share
	w2 := httptest.NewRecorder()
	shareBody := fmt.Sprintf(`{"group_id":"%s","access_mode":"link"}`, groupID)
	req2 := httptest.NewRequest(http.MethodPost, "/notes/"+nid+"/share", bytes.NewBufferString(shareBody))
	req2.Header.Set("Content-Type", "application/json")
	req2.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w2, req2)
	if w2.Code != 201 {
		t.Fatalf("share 201 got %d %s", w2.Code, w2.Body.String())
	}
	var shareResp map[string]string
	json.Unmarshal(w2.Body.Bytes(), &shareResp)
	sharedID := shareResp["shared_note_id"]
	if sharedID == "" {
		t.Fatal("shared_note_id vacío")
	}
	// member can now get note
	w3 := httptest.NewRecorder()
	req3 := httptest.NewRequest(http.MethodGet, "/notes/"+nid, nil)
	req3.Header.Set("Authorization", "Bearer "+mt)
	r.ServeHTTP(w3, req3)
	if w3.Code != 200 {
		t.Fatalf("member get after share expected 200 got %d %s", w3.Code, w3.Body.String())
	}
	// group notes list
	w4 := httptest.NewRecorder()
	req4 := httptest.NewRequest(http.MethodGet, "/groups/"+groupID+"/notes", nil)
	req4.Header.Set("Authorization", "Bearer "+mt)
	r.ServeHTTP(w4, req4)
	if w4.Code != 200 {
		t.Fatalf("group notes 200 got %d %s", w4.Code, w4.Body.String())
	}
	// unshare
	w5 := httptest.NewRecorder()
	req5 := httptest.NewRequest(http.MethodDelete, "/notes/shared/"+sharedID, nil)
	req5.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w5, req5)
	if w5.Code != 204 {
		t.Fatalf("unshare 204 got %d %s", w5.Code, w5.Body.String())
	}
}

func TestHandlerUnshareAll(t *testing.T) {
	r, _, _, social := setupRouter()
	author := uuid.NewString()
	groupID := uuid.NewString()
	social.AddAdmin(author, groupID)
	at := genToken(author, "student")
	// create and share
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"UnshareAll","visibility":"private"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w, req)
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nid := cre["note_id"]
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodPost, "/notes/"+nid+"/share", bytes.NewBufferString(fmt.Sprintf(`{"group_id":"%s","access_mode":"link"}`, groupID)))
	req2.Header.Set("Content-Type", "application/json")
	req2.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w2, req2)
	if w2.Code != 201 {
		t.Fatalf("share %d", w2.Code)
	}
	w3 := httptest.NewRecorder()
	body := fmt.Sprintf(`{"user_id":"%s","group_id":"%s"}`, author, groupID)
	req3 := httptest.NewRequest(http.MethodPost, "/notes/unshare-all", bytes.NewBufferString(body))
	req3.Header.Set("Content-Type", "application/json")
	req3.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w3, req3)
	if w3.Code != 204 {
		t.Fatalf("unshare-all 204 got %d %s", w3.Code, w3.Body.String())
	}
}

func TestHandlerListMyPagination(t *testing.T) {
	r, _, _, _ := setupRouter()
	userID := uuid.NewString()
	token := genToken(userID, "student")
	// create 3 notes
	for i := 0; i < 3; i++ {
		w := httptest.NewRecorder()
		body := fmt.Sprintf(`{"title":"Pag %d","visibility":"private"}`, i)
		req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+token)
		r.ServeHTTP(w, req)
		if w.Code != 201 {
			t.Fatalf("create pag %d failed %d %s", i, w.Code, w.Body.String())
		}
	}
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/notes/me?limit=2", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w, req)
	if w.Code != 200 {
		t.Fatalf("list me 200 got %d %s", w.Code, w.Body.String())
	}
	var resp map[string]interface{}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("invalid json %v", err)
	}
	notes, ok := resp["notes"].([]interface{})
	if !ok || len(notes) != 2 {
		t.Fatalf("expected 2 notes, got %v", resp["notes"])
	}
	if resp["next_cursor"] == nil || resp["next_cursor"] == "" {
		t.Fatalf("expected next_cursor")
	}
}

func TestHandlerExternalAttachment(t *testing.T) {
	r, _, driveMock, _ := setupRouter()
	userID := uuid.NewString()
	token := genToken(userID, "student")
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"ExtAtt","visibility":"private"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w, req)
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nid := cre["note_id"]
	// Precondición: el archivo debe existir y pertenecer al usuario en Drive
	// (VerifyFileAccess valida el trust boundary antes de registrar el adjunto).
	extID, err := driveMock.CreateFile(context.Background(), userID, "", "doc.pdf", "contenido")
	if err != nil {
		t.Fatalf("precondición: no se pudo crear archivo externo en Drive mock: %v", err)
	}
	body := fmt.Sprintf(`{"external_file_id":"%s","file_name":"doc.pdf","file_type":"application/pdf","is_inline":false}`, extID)
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodPost, "/notes/"+nid+"/attachments", bytes.NewBufferString(body))
	req2.Header.Set("Content-Type", "application/json")
	req2.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w2, req2)
	if w2.Code != 201 {
		t.Fatalf("external att 201 got %d %s", w2.Code, w2.Body.String())
	}
	var attResp map[string]interface{}
	json.Unmarshal(w2.Body.Bytes(), &attResp)
	if attResp["attachment_id"] == nil || attResp["attachment_id"] == "" {
		t.Fatal("attachment_id vacío external")
	}
}

func TestHandlerPatchSyncDrive(t *testing.T) {
	r, _, _, _ := setupRouter()
	userID := uuid.NewString()
	token := genToken(userID, "student")
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"PatchDrive","visibility":"private","content":"old"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w, req)
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nid := cre["note_id"]
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodPatch, "/notes/"+nid, bytes.NewBufferString(`{"title":"Nuevo","content":"new content","visibility":"public"}`))
	req2.Header.Set("Content-Type", "application/json")
	req2.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w2, req2)
	if w2.Code != 200 {
		t.Fatalf("patch 200 got %d %s", w2.Code, w2.Body.String())
	}
	// verify content updated
	w3 := httptest.NewRecorder()
	req3 := httptest.NewRequest(http.MethodGet, "/notes/"+nid, nil)
	req3.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w3, req3)
	if w3.Code != 200 {
		t.Fatalf("get after patch 200 got %d %s", w3.Code, w3.Body.String())
	}
	var getResp map[string]interface{}
	json.Unmarshal(w3.Body.Bytes(), &getResp)
	if getResp["content"] != "new content" {
		t.Fatalf("content not synced, got %v", getResp["content"])
	}
	if getResp["title"] != "Nuevo" {
		t.Fatalf("title not updated got %v", getResp["title"])
	}
}

// TestHandlerPatchVersionConflict valida el contrato HTTP del versionado
// optimista: PATCH con la versión vigente responde 200 y la nueva version; un
// PATCH con la versión stale responde 409 conflict.
func TestHandlerPatchVersionConflict(t *testing.T) {
	r, svc, _, _ := setupRouter()
	ctx := context.Background()
	userID := uuid.NewString()
	token := genToken(userID, "student")
	note, err := svc.Create(ctx, userID, "VersionHandler", nil, "private", nil, "")
	if err != nil {
		t.Fatalf("create failed: %v", err)
	}
	patch := func(body string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPatch, "/notes/"+note.ID, bytes.NewBufferString(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+token)
		r.ServeHTTP(w, req)
		return w
	}
	w := patch(`{"title":"v2","version":1}`)
	if w.Code != http.StatusOK {
		t.Fatalf("patch con versión vigente: %d %s", w.Code, w.Body.String())
	}
	var resp struct {
		Version int64 `json:"version"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("json inválido: %v", err)
	}
	if resp.Version != 2 {
		t.Fatalf("la respuesta debe traer la nueva version 2, got %d", resp.Version)
	}
	w2 := patch(`{"title":"stale","version":1}`)
	if w2.Code != http.StatusConflict {
		t.Fatalf("patch con versión stale debe ser 409, got %d %s", w2.Code, w2.Body.String())
	}
}

func TestConcurrentLikes(t *testing.T) {
	r, svc, _, _ := setupRouter()
	author := uuid.NewString()
	at := genToken(author, "student")
	// crear nota publica
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"ConcurrentH","visibility":"public","content":"x"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w, req)
	if w.Code != 201 {
		t.Fatalf("create %d %s", w.Code, w.Body.String())
	}
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nid := cre["note_id"]
	const workers = 10
	var wg sync.WaitGroup
	wg.Add(workers)
	codes := make([]int, workers)
	for i := 0; i < workers; i++ {
		go func(idx int) {
			defer wg.Done()
			tok := genToken(uuid.NewString(), "student")
			w2 := httptest.NewRecorder()
			req2 := httptest.NewRequest(http.MethodPost, "/notes/"+nid+"/like", nil)
			req2.Header.Set("Authorization", "Bearer "+tok)
			r.ServeHTTP(w2, req2)
			codes[idx] = w2.Code
		}(i)
	}
	wg.Wait()
	for i, c := range codes {
		if c != 201 {
			t.Fatalf("worker %d expected 201 got %d", i, c)
		}
	}
	// verificar likes_count via Get (author)
	w3 := httptest.NewRecorder()
	req3 := httptest.NewRequest(http.MethodGet, "/notes/"+nid, nil)
	req3.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w3, req3)
	if w3.Code != 200 {
		t.Fatalf("get %d %s", w3.Code, w3.Body.String())
	}
	var getResp map[string]interface{}
	json.Unmarshal(w3.Body.Bytes(), &getResp)
	if int(getResp["likes_count"].(float64)) != workers {
		t.Fatalf("likes_count esperado %d got %v", workers, getResp["likes_count"])
	}
	_ = svc
}

func TestAccessModeLinkVsRestricted(t *testing.T) {
	r, _, _, social := setupRouter()
	author := uuid.NewString()
	nonMember := uuid.NewString()
	member := uuid.NewString()
	groupID := uuid.NewString()
	social.AddAdmin(author, groupID)
	social.AddMember(member, groupID)
	at := genToken(author, "student")
	nt := genToken(nonMember, "student")
	mt := genToken(member, "student")
	// link
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"LinkH","visibility":"private","content":"link"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w, req)
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nidLink := cre["note_id"]
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodPost, "/notes/"+nidLink+"/share", bytes.NewBufferString(fmt.Sprintf(`{"group_id":"%s","access_mode":"link"}`, groupID)))
	req2.Header.Set("Content-Type", "application/json")
	req2.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w2, req2)
	if w2.Code != 201 {
		t.Fatalf("share link %d %s", w2.Code, w2.Body.String())
	}
	// nonMember debe leer con link
	w3 := httptest.NewRecorder()
	req3 := httptest.NewRequest(http.MethodGet, "/notes/"+nidLink, nil)
	req3.Header.Set("Authorization", "Bearer "+nt)
	r.ServeHTTP(w3, req3)
	if w3.Code != 200 {
		t.Fatalf("nonMember link expected 200 got %d %s", w3.Code, w3.Body.String())
	}
	// restricted
	w4 := httptest.NewRecorder()
	req4 := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"RestrH","visibility":"private","content":"restr"}`))
	req4.Header.Set("Content-Type", "application/json")
	req4.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w4, req4)
	var cre2 map[string]string
	json.Unmarshal(w4.Body.Bytes(), &cre2)
	nidRestr := cre2["note_id"]
	w5 := httptest.NewRecorder()
	req5 := httptest.NewRequest(http.MethodPost, "/notes/"+nidRestr+"/share", bytes.NewBufferString(fmt.Sprintf(`{"group_id":"%s","access_mode":"restricted"}`, groupID)))
	req5.Header.Set("Content-Type", "application/json")
	req5.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w5, req5)
	if w5.Code != 201 {
		t.Fatalf("share restricted %d %s", w5.Code, w5.Body.String())
	}
	// nonMember 404 zero-knowledge
	w6 := httptest.NewRecorder()
	req6 := httptest.NewRequest(http.MethodGet, "/notes/"+nidRestr, nil)
	req6.Header.Set("Authorization", "Bearer "+nt)
	r.ServeHTTP(w6, req6)
	if w6.Code != 404 {
		t.Fatalf("nonMember restricted expected 404 got %d %s", w6.Code, w6.Body.String())
	}
	// member 200
	w7 := httptest.NewRecorder()
	req7 := httptest.NewRequest(http.MethodGet, "/notes/"+nidRestr, nil)
	req7.Header.Set("Authorization", "Bearer "+mt)
	r.ServeHTTP(w7, req7)
	if w7.Code != 200 {
		t.Fatalf("member restricted expected 200 got %d %s", w7.Code, w7.Body.String())
	}
}

func TestListGroupNotesOrdering(t *testing.T) {
	// Usar stores explícitos para poder manipular shared_at de forma determinística
	driveMock := drive.NewMockClient()
	noteStore := service.NewMemoryNoteStore()
	attStore := service.NewMemoryAttachmentStore()
	savedStore := service.NewMemorySavedStore()
	likeStore := service.NewMemoryLikeStore()
	likeStore.SetNoteStore(noteStore)
	sharedStore := service.NewMemorySharedStore()
	social := service.NewMemorySocialResolver()
	svc := service.NewNoteService(noteStore, attStore, savedStore, likeStore, sharedStore, driveMock, social)
	validator := &middleware.SimpleHS256Validator{Secret: []byte(testSecret), Issuer: testIssuer, Audience: testAudience}
	authMw := middleware.NewAuthMiddleware(validator)
	h := NewNoteHandler(svc)
	r := gin.New()
	prot := r.Group("")
	prot.Use(authMw.RequireAuth())
	{
		prot.POST("/notes", h.Create)
		prot.POST("/notes/:id/share", h.Share)
		prot.GET("/groups/:id/notes", h.ListGroupNotes)
	}
	authorAdmin := uuid.NewString()
	authorMember := uuid.NewString()
	member := uuid.NewString()
	groupID := uuid.NewString()
	social.AddAdmin(authorAdmin, groupID)
	social.AddAdmin(authorMember, groupID) // compartir exige admin; IsAdminNote se fuerza abajo
	social.AddMember(member, groupID)
	atAdmin := genToken(authorAdmin, "student")
	atMember := genToken(authorMember, "student")
	mt := genToken(member, "student")
	// crear 4 notas via handler
	createNote := func(title, tok string) string {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(fmt.Sprintf(`{"title":"%s","visibility":"private"}`, title)))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+tok)
		r.ServeHTTP(w, req)
		var cre map[string]string
		json.Unmarshal(w.Body.Bytes(), &cre)
		return cre["note_id"]
	}
	nAdminHigh := createNote("AdminHighH", atAdmin)
	nAdminLow := createNote("AdminLowH", atAdmin)
	nMemberHigh := createNote("MemberHighH", atMember)
	nMemberLow := createNote("MemberLowH", atMember)
	share := func(nid, tok string) {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/notes/"+nid+"/share", bytes.NewBufferString(fmt.Sprintf(`{"group_id":"%s","access_mode":"link"}`, groupID)))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+tok)
		r.ServeHTTP(w, req)
		if w.Code != 201 {
			t.Fatalf("share %s %d %s", nid, w.Code, w.Body.String())
		}
	}
	share(nAdminHigh, atAdmin)
	share(nAdminLow, atAdmin)
	share(nMemberHigh, atMember)
	share(nMemberLow, atMember)
	// likes: AdminHigh 5, AdminLow 1, MemberHigh 10, MemberLow 2
	for i := 0; i < 5; i++ {
		_ = svc.Like(context.Background(), uuid.NewString(), nAdminHigh)
	}
	for i := 0; i < 1; i++ {
		_ = svc.Like(context.Background(), uuid.NewString(), nAdminLow)
	}
	for i := 0; i < 10; i++ {
		_ = svc.Like(context.Background(), uuid.NewString(), nMemberHigh)
	}
	for i := 0; i < 2; i++ {
		_ = svc.Like(context.Background(), uuid.NewString(), nMemberLow)
	}
	// Ajustar shared_at manualmente para orden determinístico
	sharedStore.SetSharedAt(nAdminHigh, parseTimeHandler("2026-01-10T10:00:00Z"))
	sharedStore.SetIsAdminNote(nAdminHigh, true)
	sharedStore.SetSharedAt(nAdminLow, parseTimeHandler("2026-01-10T11:00:00Z"))
	sharedStore.SetIsAdminNote(nAdminLow, true)
	sharedStore.SetSharedAt(nMemberHigh, parseTimeHandler("2026-01-10T12:00:00Z"))
	sharedStore.SetIsAdminNote(nMemberHigh, false)
	sharedStore.SetSharedAt(nMemberLow, parseTimeHandler("2026-01-10T09:00:00Z"))
	sharedStore.SetIsAdminNote(nMemberLow, false)
	// list inicial 4
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/groups/"+groupID+"/notes", nil)
	req.Header.Set("Authorization", "Bearer "+mt)
	r.ServeHTTP(w, req)
	if w.Code != 200 {
		t.Fatalf("list group notes %d %s", w.Code, w.Body.String())
	}
	var resp map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &resp)
	arr, ok := resp["notes"].([]interface{})
	if !ok || len(arr) != 4 {
		t.Fatalf("expected 4 notes got %v", resp["notes"])
	}
	getTitle := func(m interface{}) string {
		return m.(map[string]interface{})["title"].(string)
	}
	if getTitle(arr[0]) != "AdminHighH" {
		t.Fatalf("pos0 esperado AdminHighH got %s", getTitle(arr[0]))
	}
	if getTitle(arr[1]) != "AdminLowH" {
		t.Fatalf("pos1 esperado AdminLowH got %s", getTitle(arr[1]))
	}
	if getTitle(arr[2]) != "MemberHighH" {
		t.Fatalf("pos2 esperado MemberHighH got %s", getTitle(arr[2]))
	}
	if getTitle(arr[3]) != "MemberLowH" {
		t.Fatalf("pos3 esperado MemberLowH got %s", getTitle(arr[3]))
	}
	// --- Desempate por fecha: mismo likes (3) y mismo is_admin_note, debe ordenar por shared_at DESC ---
	nTieRecent := createNote("TieRecentH", atMember)
	nTieOld := createNote("TieOldH", atMember)
	share(nTieRecent, atMember)
	share(nTieOld, atMember)
	for i := 0; i < 3; i++ {
		_ = svc.Like(context.Background(), uuid.NewString(), nTieRecent)
		_ = svc.Like(context.Background(), uuid.NewString(), nTieOld)
	}
	sharedStore.SetSharedAt(nTieRecent, parseTimeHandler("2026-01-10T13:00:00Z"))
	sharedStore.SetIsAdminNote(nTieRecent, false)
	sharedStore.SetSharedAt(nTieOld, parseTimeHandler("2026-01-10T10:30:00Z"))
	sharedStore.SetIsAdminNote(nTieOld, false)
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodGet, "/groups/"+groupID+"/notes", nil)
	req2.Header.Set("Authorization", "Bearer "+mt)
	r.ServeHTTP(w2, req2)
	if w2.Code != 200 {
		t.Fatalf("list tie group notes %d %s", w2.Code, w2.Body.String())
	}
	var resp2 map[string]interface{}
	json.Unmarshal(w2.Body.Bytes(), &resp2)
	arr2, ok := resp2["notes"].([]interface{})
	if !ok || len(arr2) != 6 {
		t.Fatalf("expected 6 notes tie got %v", resp2["notes"])
	}
	// Orden esperado: AdminHigh(5), AdminLow(1) luego MemberHigh(10), TieRecent(3 reciente), TieOld(3 viejo), MemberLow(2)
	expected := []string{"AdminHighH", "AdminLowH", "MemberHighH", "TieRecentH", "TieOldH", "MemberLowH"}
	for i, exp := range expected {
		if getTitle(arr2[i]) != exp {
			t.Fatalf("orden tie pos %d esperado %s got %s", i, exp, getTitle(arr2[i]))
		}
	}
	// Verificación adicional de desempate
	var idxRecent, idxOld int = -1, -1
	for i, m := range arr2 {
		title := getTitle(m)
		if title == "TieRecentH" {
			idxRecent = i
		}
		if title == "TieOldH" {
			idxOld = i
		}
	}
	if idxRecent == -1 || idxOld == -1 {
		t.Fatalf("no se encontraron tie notes")
	}
	if idxRecent > idxOld {
		t.Fatalf("desempate handler falló: TieRecent debe antes que TieOld, idxRecent=%d idxOld=%d", idxRecent, idxOld)
	}
}

func parseTimeHandler(s string) time.Time {
	t, _ := time.Parse(time.RFC3339, s)
	return t
}

// --- Etapa feat/notes-access-restricted-mode: endpoint access + share restricted ---

func TestHandlerGetAccessAuthor200(t *testing.T) {
	r, _, _, _ := setupRouter()
	author := uuid.NewString()
	at := genToken(author, "student")
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"AccessH","visibility":"private","content":"hola"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w, req)
	if w.Code != 201 {
		t.Fatalf("create %d %s", w.Code, w.Body.String())
	}
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nid := cre["note_id"]
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodGet, "/notes/"+nid+"/access", nil)
	req2.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w2, req2)
	if w2.Code != 200 {
		t.Fatalf("access author esperaba 200 got %d %s", w2.Code, w2.Body.String())
	}
	var resp map[string]interface{}
	json.Unmarshal(w2.Body.Bytes(), &resp)
	if resp["can_read"] != true {
		t.Fatalf("can_read debe ser true, got %v", resp)
	}
	if resp["access_mode"] != "owner" {
		t.Fatalf("access_mode debe ser owner, got %v", resp)
	}
	du, _ := resp["drive_url"].(string)
	if !strings.Contains(du, "drive.google.com") {
		t.Fatalf("drive_url debe apuntar a Drive, got %q", du)
	}
}

func TestHandlerGetAccessNotFound404(t *testing.T) {
	r, _, _, _ := setupRouter()
	tok := genToken(uuid.NewString(), "student")
	for _, id := range []string{uuid.NewString(), "no-uuid"} {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodGet, "/notes/"+id+"/access", nil)
		req.Header.Set("Authorization", "Bearer "+tok)
		r.ServeHTTP(w, req)
		if w.Code != 404 {
			t.Fatalf("id %s esperaba 404 got %d %s", id, w.Code, w.Body.String())
		}
	}
}

func TestHandlerGetAccessZeroKnowledge404(t *testing.T) {
	r, _, _, _ := setupRouter()
	author := uuid.NewString()
	other := uuid.NewString()
	at := genToken(author, "student")
	ot := genToken(other, "student")
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"PrivH","visibility":"private"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w, req)
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nid := cre["note_id"]
	// privada sin compartir para no autor -> 404 (no 403: zero-knowledge)
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodGet, "/notes/"+nid+"/access", nil)
	req2.Header.Set("Authorization", "Bearer "+ot)
	r.ServeHTTP(w2, req2)
	if w2.Code != 404 {
		t.Fatalf("esperaba 404 got %d %s", w2.Code, w2.Body.String())
	}
	// mismo error canónico que una nota inexistente (anti-enumeración)
	w3 := httptest.NewRecorder()
	req3 := httptest.NewRequest(http.MethodGet, "/notes/"+uuid.NewString()+"/access", nil)
	req3.Header.Set("Authorization", "Bearer "+ot)
	r.ServeHTTP(w3, req3)
	if w3.Body.String() != w2.Body.String() {
		t.Fatalf("respuesta indistinguible esperada: privada=%s inexistente=%s", w2.Body.String(), w3.Body.String())
	}
}

func TestHandlerGetAccessRestrictedFlow(t *testing.T) {
	r, _, _, social := setupRouter()
	author := uuid.NewString()
	member := uuid.NewString()
	outsider := uuid.NewString()
	groupID := uuid.NewString()
	social.AddAdmin(author, groupID)
	social.AddMember(member, groupID)
	at := genToken(author, "student")
	mt := genToken(member, "student")
	ot := genToken(outsider, "student")
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"RestrFlowH","visibility":"private","content":"r"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w, req)
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nid := cre["note_id"]
	// miembro sin share -> 404 zero-knowledge
	w0 := httptest.NewRecorder()
	req0 := httptest.NewRequest(http.MethodGet, "/notes/"+nid+"/access", nil)
	req0.Header.Set("Authorization", "Bearer "+mt)
	r.ServeHTTP(w0, req0)
	if w0.Code != 404 {
		t.Fatalf("miembro sin share esperaba 404 got %d %s", w0.Code, w0.Body.String())
	}
	// compartir restricted
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodPost, "/notes/"+nid+"/share", bytes.NewBufferString(fmt.Sprintf(`{"group_id":"%s","access_mode":"restricted"}`, groupID)))
	req2.Header.Set("Content-Type", "application/json")
	req2.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w2, req2)
	if w2.Code != 201 {
		t.Fatalf("share restricted %d %s", w2.Code, w2.Body.String())
	}
	// miembro -> 200 restricted
	w3 := httptest.NewRecorder()
	req3 := httptest.NewRequest(http.MethodGet, "/notes/"+nid+"/access", nil)
	req3.Header.Set("Authorization", "Bearer "+mt)
	r.ServeHTTP(w3, req3)
	if w3.Code != 200 {
		t.Fatalf("miembro restricted esperaba 200 got %d %s", w3.Code, w3.Body.String())
	}
	var resp map[string]interface{}
	json.Unmarshal(w3.Body.Bytes(), &resp)
	if resp["access_mode"] != "restricted" || resp["can_read"] != true {
		t.Fatalf("respuesta inesperada: %v", resp)
	}
	// outsider -> 404 zero-knowledge
	w4 := httptest.NewRecorder()
	req4 := httptest.NewRequest(http.MethodGet, "/notes/"+nid+"/access", nil)
	req4.Header.Set("Authorization", "Bearer "+ot)
	r.ServeHTTP(w4, req4)
	if w4.Code != 404 {
		t.Fatalf("outsider restricted esperaba 404 got %d %s", w4.Code, w4.Body.String())
	}
}

func TestHandlerShareRestrictedGrantsDrive(t *testing.T) {
	r, svc, driveMock, social := setupRouter()
	md := service.NewMemoryMemberDirectory()
	svc.SetMemberDirectory(md)
	author := uuid.NewString()
	groupID := uuid.NewString()
	social.AddAdmin(author, groupID)
	md.SetEmails(groupID, []string{"a@x.com", "b@x.com"})
	at := genToken(author, "student")
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"RestrGrantsH","visibility":"private"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w, req)
	var cre map[string]string
	json.Unmarshal(w.Body.Bytes(), &cre)
	nid := cre["note_id"]
	w2 := httptest.NewRecorder()
	req2 := httptest.NewRequest(http.MethodPost, "/notes/"+nid+"/share", bytes.NewBufferString(fmt.Sprintf(`{"group_id":"%s","access_mode":"restricted"}`, groupID)))
	req2.Header.Set("Content-Type", "application/json")
	req2.Header.Set("Authorization", "Bearer "+at)
	r.ServeHTTP(w2, req2)
	if w2.Code != 201 {
		t.Fatalf("share restricted %d %s", w2.Code, w2.Body.String())
	}
	if len(driveMock.GrantCalls) != 2 {
		t.Fatalf("esperaba 2 grants, got %d (%v)", len(driveMock.GrantCalls), driveMock.GrantCalls)
	}
	for _, gc := range driveMock.GrantCalls {
		if gc.Role != "reader" {
			t.Fatalf("role debe ser reader, got %q", gc.Role)
		}
	}
}

func TestHandlerDeleteNoteAndAllFiles(t *testing.T) {
	r, svc, files, _ := setupRouter()
	ctx := context.Background()
	owner := uuid.NewString()
	note, err := svc.Create(ctx, owner, "Delete test", nil, "private", stringPtrForDelete("body"), "")
	if err != nil {
		t.Fatal(err)
	}
	att, err := svc.AddAttachment(ctx, owner, note.ID, "image.png", "image/png", testPNGBytes, true)
	if err != nil {
		t.Fatal(err)
	}
	doc, err := svc.AddAttachment(ctx, owner, note.ID, "guide.pdf", "application/pdf", []byte("%PDF-1.4"), false)
	if err != nil {
		t.Fatal(err)
	}
	call := func(method, path, user string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, path, nil)
		req.Header.Set("Authorization", "Bearer "+genToken(user, "student"))
		w := httptest.NewRecorder()
		r.ServeHTTP(w, req)
		return w
	}
	if w := call("DELETE", "/notes/"+note.ID, uuid.NewString()); w.Code != 404 {
		t.Fatal(w.Code)
	}
	if w := call("DELETE", "/notes/"+note.ID+"/attachments/"+att.ID, uuid.NewString()); w.Code != 403 {
		t.Fatal(w.Code)
	}
	if w := call("DELETE", "/notes/"+note.ID+"/attachments/"+att.ID, owner); w.Code != 204 {
		t.Fatal(w.Code)
	}
	if files.HasFile(att.ExternalFileID) || !files.HasFile(doc.ExternalFileID) {
		t.Fatal("individual cleanup failed")
	}
	if w := call("GET", "/notes/"+note.ID, owner); w.Code != 200 || strings.Contains(w.Body.String(), att.ID) || !strings.Contains(w.Body.String(), doc.ID) {
		t.Fatal("reload attachments failed")
	}
	if w := call("DELETE", "/notes/"+note.ID, owner); w.Code != 204 {
		t.Fatal(w.Code)
	}
	if files.HasFile(*note.ExternalFileID) || files.HasFile(doc.ExternalFileID) {
		t.Fatal("note left remote files")
	}
	if w := call("GET", "/notes/"+note.ID, owner); w.Code != 404 {
		t.Fatal(w.Code)
	}
	if w := call("DELETE", "/notes/"+note.ID, owner); w.Code != 404 {
		t.Fatal(w.Code)
	}
}
func stringPtrForDelete(value string) *string { return &value }

func TestHandlerReconcileDriveDeletions(t *testing.T) {
	r, svc, files, _ := setupRouter()
	ctx := context.Background()
	owner := uuid.NewString()
	note, err := svc.Create(ctx, owner, "Reconcile test", nil, "private", stringPtrForDelete("body"), "")
	if err != nil {
		t.Fatal(err)
	}
	att, err := svc.AddAttachment(ctx, owner, note.ID, "image.png", "image/png", testPNGBytes, true)
	if err != nil {
		t.Fatal(err)
	}
	call := func(user string) *httptest.ResponseRecorder {
		req := httptest.NewRequest("POST", "/notes/reconcile", nil)
		if user != "" {
			req.Header.Set("Authorization", "Bearer "+genToken(user, "student"))
		}
		w := httptest.NewRecorder()
		r.ServeHTTP(w, req)
		return w
	}
	if w := call(""); w.Code != 401 {
		t.Fatalf("sin token: %d", w.Code)
	}
	// Todo existe: resumen en ceros.
	w := call(owner)
	if w.Code != 200 {
		t.Fatalf("reconcile: %d %s", w.Code, w.Body.String())
	}
	var zero struct {
		RemovedNotes       int      `json:"removed_notes"`
		RemovedAttachments int      `json:"removed_attachments"`
		Pending            int      `json:"pending"`
		RemovedNoteIDs     []string `json:"removed_note_ids"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &zero); err != nil {
		t.Fatal(err)
	}
	if zero.RemovedNotes != 0 || zero.RemovedAttachments != 0 {
		t.Fatalf("sin eliminaciones externas: %+v", zero)
	}
	// Borrado externo del adjunto: se reconcilia solo él.
	if err := files.DeleteAttachment(ctx, owner, att.ExternalFileID); err != nil {
		t.Fatal(err)
	}
	w = call(owner)
	if w.Code != 200 {
		t.Fatalf("reconcile attachment: %d", w.Code)
	}
	var one struct {
		RemovedNotes       int `json:"removed_notes"`
		RemovedAttachments int `json:"removed_attachments"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &one); err != nil {
		t.Fatal(err)
	}
	if one.RemovedNotes != 0 || one.RemovedAttachments != 1 {
		t.Fatalf("resumen attachment: %+v", one)
	}
	// Borrado externo del .md: se reconcilia la nota completa.
	if err := files.DeleteFile(ctx, owner, *note.ExternalFileID); err != nil {
		t.Fatal(err)
	}
	w = call(owner)
	if w.Code != 200 {
		t.Fatalf("reconcile nota: %d", w.Code)
	}
	var two struct {
		RemovedNotes   int      `json:"removed_notes"`
		RemovedNoteIDs []string `json:"removed_note_ids"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &two); err != nil {
		t.Fatal(err)
	}
	if two.RemovedNotes != 1 || len(two.RemovedNoteIDs) != 1 || two.RemovedNoteIDs[0] != note.ID {
		t.Fatalf("resumen nota: %+v", two)
	}
}

// Likes desde la pestaña de notas del grupo: un miembro (no autor) puede dar
// like a una nota compartida en modo restricted, y GET /groups/:id/notes
// refleja is_liked solo para quien dio like, con el contador exacto.
func TestGroupNotesLikeFromMember(t *testing.T) {
	r, _, _, social := setupRouter()
	author := uuid.NewString()
	member := uuid.NewString()
	other := uuid.NewString()
	groupID := uuid.NewString()
	social.AddAdmin(author, groupID)
	social.AddMember(member, groupID)
	social.AddMember(other, groupID)
	authorTok := genToken(author, "student")
	memberTok := genToken(member, "student")
	otherTok := genToken(other, "student")

	do := func(method, path, tok, body string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(method, path, bytes.NewBufferString(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+tok)
		r.ServeHTTP(w, req)
		return w
	}
	w := do(http.MethodPost, "/notes", authorTok, `{"title":"Nota del grupo","visibility":"private"}`)
	var cre map[string]string
	_ = json.Unmarshal(w.Body.Bytes(), &cre)
	noteID := cre["note_id"]
	if w = do(http.MethodPost, "/notes/"+noteID+"/share", authorTok,
		fmt.Sprintf(`{"group_id":"%s","access_mode":"restricted"}`, groupID)); w.Code != http.StatusCreated {
		t.Fatalf("share: %d %s", w.Code, w.Body.String())
	}

	listItem := func(tok string) map[string]interface{} {
		t.Helper()
		w := do(http.MethodGet, "/groups/"+groupID+"/notes", tok, "")
		if w.Code != http.StatusOK {
			t.Fatalf("list: %d %s", w.Code, w.Body.String())
		}
		var resp struct {
			Notes []map[string]interface{} `json:"notes"`
		}
		_ = json.Unmarshal(w.Body.Bytes(), &resp)
		if len(resp.Notes) != 1 {
			t.Fatalf("esperaba 1 nota, got %v", resp.Notes)
		}
		return resp.Notes[0]
	}

	if it := listItem(memberTok); it["is_liked"] != false || it["likes_count"].(float64) != 0 {
		t.Fatalf("estado inicial: %v", it)
	}
	if w = do(http.MethodPost, "/notes/"+noteID+"/like", memberTok, ""); w.Code != http.StatusCreated {
		t.Fatalf("like miembro: %d %s", w.Code, w.Body.String())
	}
	if it := listItem(memberTok); it["is_liked"] != true || it["likes_count"].(float64) != 1 {
		t.Fatalf("tras like (miembro): %v", it)
	}
	// Otro miembro ve el contador, pero no el corazón de otro.
	if it := listItem(otherTok); it["is_liked"] != false || it["likes_count"].(float64) != 1 {
		t.Fatalf("tras like (otro miembro): %v", it)
	}
	if w = do(http.MethodDelete, "/notes/"+noteID+"/like", memberTok, ""); w.Code != http.StatusNoContent {
		t.Fatalf("unlike: %d %s", w.Code, w.Body.String())
	}
	if it := listItem(memberTok); it["is_liked"] != false || it["likes_count"].(float64) != 0 {
		t.Fatalf("tras unlike: %v", it)
	}
	// Un externo al grupo no puede dar like a la nota restricted.
	outsider := genToken(uuid.NewString(), "student")
	if w = do(http.MethodPost, "/notes/"+noteID+"/like", outsider, ""); w.Code != http.StatusNotFound {
		t.Fatalf("like externo esperaba 404, got %d %s", w.Code, w.Body.String())
	}
}

// GET /groups/:id/notes y POST /notes/:id/share exponen link_url solo para
// vínculos Link cuando hay origen configurado; Restricted y el modo sin origen
// conservan el contrato previo sin el campo.
func TestGroupNoteLinkURLOnlyForLinkShares(t *testing.T) {
	r, svc, _, social := setupRouter()
	svc.SetPublicAppURL("https://sigma.test/")
	owner := uuid.NewString()
	member := uuid.NewString()
	groupID := uuid.NewString()
	social.AddAdmin(owner, groupID)
	social.AddMember(member, groupID)
	ownerTok := genToken(owner, "student")
	memberTok := genToken(member, "student")

	do := func(method, path, tok, body string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(method, path, bytes.NewBufferString(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+tok)
		r.ServeHTTP(w, req)
		return w
	}
	createNote := func(title string) string {
		t.Helper()
		w := do(http.MethodPost, "/notes", ownerTok, fmt.Sprintf(`{"title":"%s","visibility":"private"}`, title))
		if w.Code != http.StatusCreated {
			t.Fatalf("create %s: %d %s", title, w.Code, w.Body.String())
		}
		var cre map[string]string
		if err := json.Unmarshal(w.Body.Bytes(), &cre); err != nil {
			t.Fatal(err)
		}
		return cre["note_id"]
	}
	share := func(noteID, mode string) map[string]interface{} {
		t.Helper()
		w := do(http.MethodPost, "/notes/"+noteID+"/share", ownerTok,
			fmt.Sprintf(`{"group_id":"%s","access_mode":"%s"}`, groupID, mode))
		if w.Code != http.StatusCreated {
			t.Fatalf("share %s (%s): %d %s", noteID, mode, w.Code, w.Body.String())
		}
		var resp map[string]interface{}
		if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
			t.Fatal(err)
		}
		return resp
	}

	linkNote := createNote("Link URL")
	linkResp := share(linkNote, "link")
	wantLink := "https://sigma.test/notes/" + linkNote
	if linkResp["link_url"] != wantLink {
		t.Fatalf("POST share link_url = %v; want %s", linkResp["link_url"], wantLink)
	}
	if linkResp["shared_note_id"] == "" || linkResp["shared_note_id"] == nil {
		t.Fatalf("POST share sin shared_note_id: %v", linkResp)
	}

	restrictedNote := createNote("Restricted sin URL")
	restrictedResp := share(restrictedNote, "restricted")
	if _, present := restrictedResp["link_url"]; present {
		t.Fatalf("Restricted no debe emitir link_url: %v", restrictedResp)
	}

	list := func() map[string]map[string]interface{} {
		t.Helper()
		w := do(http.MethodGet, "/groups/"+groupID+"/notes", memberTok, "")
		if w.Code != http.StatusOK {
			t.Fatalf("list: %d %s", w.Code, w.Body.String())
		}
		var resp struct {
			Notes []map[string]interface{} `json:"notes"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
			t.Fatal(err)
		}
		byID := make(map[string]map[string]interface{}, len(resp.Notes))
		for _, it := range resp.Notes {
			byID[it["id"].(string)] = it
		}
		return byID
	}

	byID := list()
	if got := byID[linkNote]["link_url"]; got != wantLink {
		t.Fatalf("list Link link_url = %v; want %s", got, wantLink)
	}
	if _, present := byID[restrictedNote]["link_url"]; present {
		t.Fatalf("list Restricted no debe emitir link_url: %v", byID[restrictedNote])
	}

	// Sin origen configurado se omite link_url (contrato legacy).
	svc.SetPublicAppURL("")
	byID = list()
	if _, present := byID[linkNote]["link_url"]; present {
		t.Fatalf("sin origen configurado no debe emitir link_url: %v", byID[linkNote])
	}
}

// GET /groups/:id/notes expone access_mode, shared_note_id y
// permission_sync_status de cada nota compartida para distinguir Link de
// Restricted y permitir retirar shares propios tras recargar.
func TestListGroupNotesEmitsShareMetadata(t *testing.T) {
	r, _, _, social := setupRouter()
	owner := uuid.NewString()
	member := uuid.NewString()
	groupID := uuid.NewString()
	social.AddAdmin(owner, groupID)
	social.AddMember(member, groupID)
	ownerTok := genToken(owner, "student")
	memberTok := genToken(member, "student")

	do := func(method, path, tok, body string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(method, path, bytes.NewBufferString(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+tok)
		r.ServeHTTP(w, req)
		return w
	}
	createAndShare := func(title, mode string) (noteID, sharedID string) {
		t.Helper()
		w := do(http.MethodPost, "/notes", ownerTok, fmt.Sprintf(`{"title":"%s","visibility":"private"}`, title))
		if w.Code != http.StatusCreated {
			t.Fatalf("create %s: %d %s", title, w.Code, w.Body.String())
		}
		var cre map[string]string
		_ = json.Unmarshal(w.Body.Bytes(), &cre)
		w = do(http.MethodPost, "/notes/"+cre["note_id"]+"/share", ownerTok,
			fmt.Sprintf(`{"group_id":"%s","access_mode":"%s"}`, groupID, mode))
		if w.Code != http.StatusCreated {
			t.Fatalf("share %s: %d %s", title, w.Code, w.Body.String())
		}
		var sh map[string]string
		_ = json.Unmarshal(w.Body.Bytes(), &sh)
		if sh["shared_note_id"] == "" {
			t.Fatalf("share %s sin shared_note_id: %v", title, sh)
		}
		return cre["note_id"], sh["shared_note_id"]
	}

	linkNote, linkShareID := createAndShare("Link note", "link")
	restrictedNote, restrictedShareID := createAndShare("Restricted note", "restricted")

	w := do(http.MethodGet, "/groups/"+groupID+"/notes", memberTok, "")
	if w.Code != http.StatusOK {
		t.Fatalf("list: %d %s", w.Code, w.Body.String())
	}
	var resp struct {
		Notes []map[string]interface{} `json:"notes"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if len(resp.Notes) != 2 {
		t.Fatalf("esperaba 2 notas, got %v", resp.Notes)
	}
	byID := map[string]map[string]interface{}{}
	for _, it := range resp.Notes {
		byID[it["id"].(string)] = it
	}
	linkItem := byID[linkNote]
	if linkItem == nil {
		t.Fatalf("falta la nota link: %v", byID)
	}
	if linkItem["access_mode"] != "link" || linkItem["shared_note_id"] != linkShareID {
		t.Fatalf("metadatos link inesperados: %v", linkItem)
	}
	if linkItem["permission_sync_status"] != "in_sync" {
		t.Fatalf("permission_sync_status link inesperado: %v", linkItem)
	}
	restrItem := byID[restrictedNote]
	if restrItem == nil {
		t.Fatalf("falta la nota restricted: %v", byID)
	}
	if restrItem["access_mode"] != "restricted" || restrItem["shared_note_id"] != restrictedShareID {
		t.Fatalf("metadatos restricted inesperados: %v", restrItem)
	}
	if restrItem["permission_sync_status"] != "in_sync" {
		t.Fatalf("permission_sync_status restricted inesperado: %v", restrItem)
	}

	// Tras dejar de compartir, la nota sale del listado del grupo.
	if w := do(http.MethodDelete, "/notes/shared/"+linkShareID, ownerTok, ""); w.Code != http.StatusNoContent {
		t.Fatalf("unshare: %d %s", w.Code, w.Body.String())
	}
	w = do(http.MethodGet, "/groups/"+groupID+"/notes", memberTok, "")
	if w.Code != http.StatusOK {
		t.Fatalf("list tras unshare: %d %s", w.Code, w.Body.String())
	}
	resp.Notes = nil
	_ = json.Unmarshal(w.Body.Bytes(), &resp)
	if len(resp.Notes) != 1 || resp.Notes[0]["id"] != restrictedNote {
		t.Fatalf("solo debe quedar la restricted: %v", resp.Notes)
	}
}

type fakeGroupAuthorProfiles struct {
	profiles map[string]model.AuthorPublicProfile
	calls    int
	gotIDs   [][]string
}

func (f *fakeGroupAuthorProfiles) LookupPublicProfiles(_ context.Context, ids []string) (map[string]model.AuthorPublicProfile, error) {
	f.calls++
	f.gotIDs = append(f.gotIDs, append([]string(nil), ids...))
	out := map[string]model.AuthorPublicProfile{}
	for _, id := range ids {
		if p, ok := f.profiles[id]; ok {
			out[id] = p
		}
	}
	return out, nil
}

// GET /groups/:id/notes expone el perfil público del autor (sin user_id,
// correo ni UUID), resuelto en un lote por página, y can_unshare según autor o
// admin del grupo. Sin resolvedor, el listado sigue funcionando sin author_*.
func TestListGroupNotesAuthorProfileAndCanUnshare(t *testing.T) {
	r, svc, _, social := setupRouter()
	authorA, authorB := uuid.NewString(), uuid.NewString()
	groupAdmin, member := uuid.NewString(), uuid.NewString()
	groupID := uuid.NewString()
	social.AddSharer(authorA, groupID)
	social.AddAdmin(authorB, groupID)
	social.AddAdmin(groupAdmin, groupID)
	social.AddMember(member, groupID)

	validPhoto := "data:image/png;base64,AAAA"
	fake := &fakeGroupAuthorProfiles{profiles: map[string]model.AuthorPublicProfile{
		authorA: {
			PublicID:    "a8kp92mqwx7r",
			DisplayName: "Ana Pérez",
			PhotoURL:    validPhoto,
		},
		authorB: {DisplayName: "Beto"},
	}}
	svc.SetAuthorPublicProfileResolver(fake)

	do := func(method, path, tok, body string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(method, path, bytes.NewBufferString(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+tok)
		r.ServeHTTP(w, req)
		return w
	}
	createAndShare := func(authorTok, title string) (noteID, sharedID string) {
		t.Helper()
		w := do(http.MethodPost, "/notes", authorTok, fmt.Sprintf(`{"title":"%s","visibility":"private"}`, title))
		if w.Code != http.StatusCreated {
			t.Fatalf("create %s: %d %s", title, w.Code, w.Body.String())
		}
		var cre map[string]string
		_ = json.Unmarshal(w.Body.Bytes(), &cre)
		w = do(http.MethodPost, "/notes/"+cre["note_id"]+"/share", authorTok,
			fmt.Sprintf(`{"group_id":"%s","access_mode":"link"}`, groupID))
		if w.Code != http.StatusCreated {
			t.Fatalf("share %s: %d %s", title, w.Code, w.Body.String())
		}
		var sh map[string]string
		_ = json.Unmarshal(w.Body.Bytes(), &sh)
		if sh["shared_note_id"] == "" {
			t.Fatalf("share %s sin shared_note_id: %v", title, sh)
		}
		return cre["note_id"], sh["shared_note_id"]
	}
	noteA, shareA := createAndShare(genToken(authorA, "student"), "Nota de Ana")
	noteB, shareB := createAndShare(genToken(authorB, "student"), "Nota de Beto")

	list := func(tok string) (map[string]map[string]interface{}, string) {
		t.Helper()
		fake.calls = 0
		fake.gotIDs = nil
		w := do(http.MethodGet, "/groups/"+groupID+"/notes", tok, "")
		if w.Code != http.StatusOK {
			t.Fatalf("list: %d %s", w.Code, w.Body.String())
		}
		if fake.calls != 1 {
			t.Fatalf("debe resolver perfiles en un lote por página, llamadas=%d", fake.calls)
		}
		if len(fake.gotIDs) != 1 || len(fake.gotIDs[0]) != 2 {
			t.Fatalf("ids de autores consultados: %+v", fake.gotIDs)
		}
		var resp struct {
			Notes []map[string]interface{} `json:"notes"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
			t.Fatal(err)
		}
		byID := map[string]map[string]interface{}{}
		for _, it := range resp.Notes {
			byID[it["id"].(string)] = it
		}
		return byID, w.Body.String()
	}

	memberTok := genToken(member, "student")
	byID, body := list(memberTok)
	if len(byID) != 2 {
		t.Fatalf("esperaba 2 notas, got %+v", byID)
	}
	for _, leaked := range []string{"user_id", "email", "author_email", "author_user_id"} {
		if strings.Contains(body, `"`+leaked+`"`) {
			t.Fatalf("respuesta filtró campo %q: %s", leaked, body)
		}
	}
	if strings.Contains(body, authorA) || strings.Contains(body, authorB) {
		t.Fatalf("respuesta no debe exponer UUID de autor: %s", body)
	}
	itemA := byID[noteA]
	if itemA == nil {
		t.Fatalf("falta nota de Ana: %+v", byID)
	}
	if itemA["author_public_id"] != "a8kp92mqwx7r" || itemA["author_display_name"] != "Ana Pérez" || itemA["author_photo_url"] != validPhoto {
		t.Fatalf("perfil público de Ana inesperado: %+v", itemA)
	}
	if itemA["can_unshare"] != false {
		t.Fatalf("miembro común no debe poder retirar share ajeno: %+v", itemA)
	}
	if itemA["access_mode"] != "link" || itemA["shared_note_id"] != shareA || itemA["permission_sync_status"] != "in_sync" {
		t.Fatalf("metadatos de share inesperados: %+v", itemA)
	}
	itemB := byID[noteB]
	if itemB == nil {
		t.Fatalf("falta nota de Beto: %+v", byID)
	}
	if itemB["author_display_name"] != "Beto" {
		t.Fatalf("nombre de Beto inesperado: %+v", itemB)
	}
	if _, present := itemB["author_public_id"]; present {
		t.Fatalf("sin public_id no debe emitirse author_public_id: %+v", itemB)
	}
	if _, present := itemB["author_photo_url"]; present {
		t.Fatalf("sin foto no debe emitirse author_photo_url: %+v", itemB)
	}
	if itemB["can_unshare"] != false || itemB["shared_note_id"] != shareB {
		t.Fatalf("item B inesperado: %+v", itemB)
	}

	// Autor no admin: solo puede retirar su propia nota.
	byAuthor, _ := list(genToken(authorA, "student"))
	if byAuthor[noteA]["can_unshare"] != true || byAuthor[noteB]["can_unshare"] != false {
		t.Fatalf("autor no admin debe poder retirar solo la propia: A=%+v B=%+v", byAuthor[noteA], byAuthor[noteB])
	}
	// Admin del grupo que no es autor: puede retirar cualquier share del grupo.
	byAdmin, _ := list(genToken(groupAdmin, "student"))
	if byAdmin[noteA]["can_unshare"] != true || byAdmin[noteB]["can_unshare"] != true {
		t.Fatalf("admin del grupo debe poder retirar shares: A=%+v B=%+v", byAdmin[noteA], byAdmin[noteB])
	}

	// Sin resolvedor (legacy/nil): el listado responde y omite author_*.
	svc.SetAuthorPublicProfileResolver(nil)
	fake.calls = 0
	w := do(http.MethodGet, "/groups/"+groupID+"/notes", memberTok, "")
	if w.Code != http.StatusOK {
		t.Fatalf("list sin resolvedor: %d %s", w.Code, w.Body.String())
	}
	if fake.calls != 0 {
		t.Fatalf("nil resolver no debe invocar Identity: %d", fake.calls)
	}
	var legacyResp struct {
		Notes []map[string]interface{} `json:"notes"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &legacyResp); err != nil {
		t.Fatal(err)
	}
	if len(legacyResp.Notes) != 2 {
		t.Fatalf("listado legacy inesperado: %+v", legacyResp.Notes)
	}
	for _, it := range legacyResp.Notes {
		for _, key := range []string{"author_public_id", "author_display_name", "author_photo_url"} {
			if _, present := it[key]; present {
				t.Fatalf("sin resolvedor no debe emitir %s: %+v", key, it)
			}
		}
	}
}

// GET /notes/me trae likes_count e is_liked reales: un like dado desde otro
// lugar (p. ej. la pestaña de notas del grupo) se ve en "Mis notas" sin abrir
// la nota.
func TestListMyIncludesIsLiked(t *testing.T) {
	r, svc, _, _ := setupRouter()
	author := uuid.NewString()
	tok := genToken(author, "student")
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"Mi nota","visibility":"private"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+tok)
	r.ServeHTTP(w, req)
	var cre map[string]string
	_ = json.Unmarshal(w.Body.Bytes(), &cre)
	noteID := cre["note_id"]
	if err := svc.Like(context.Background(), author, noteID); err != nil {
		t.Fatalf("like propio: %v", err)
	}
	if err := svc.Like(context.Background(), uuid.NewString(), noteID); err == nil {
		t.Fatal("un extraño no debería poder dar like a una nota privada")
	}

	w = httptest.NewRecorder()
	req = httptest.NewRequest(http.MethodGet, "/notes/me", nil)
	req.Header.Set("Authorization", "Bearer "+tok)
	r.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("list my: %d %s", w.Code, w.Body.String())
	}
	var resp struct {
		Notes []map[string]interface{} `json:"notes"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &resp)
	if len(resp.Notes) != 1 {
		t.Fatalf("esperaba 1 nota, got %v", resp.Notes)
	}
	if resp.Notes[0]["is_liked"] != true || resp.Notes[0]["likes_count"].(float64) != 1 {
		t.Fatalf("esperaba is_liked=true y likes_count=1, got %v", resp.Notes[0])
	}
}
