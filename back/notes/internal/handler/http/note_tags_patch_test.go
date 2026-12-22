package http

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/google/uuid"
)

func TestHandlerPatchTags(t *testing.T) {
	r, _, _, _ := setupRouter()
	userID := uuid.NewString()
	token := genToken(userID, "student")

	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/notes", bytes.NewBufferString(`{"title":"Con etiquetas","visibility":"private","content":"old","tags":["#Cálculo","Ejemplo"]}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+token)
	r.ServeHTTP(w, req)
	if w.Code != http.StatusCreated {
		t.Fatalf("create: expected 201, got %d body %s", w.Code, w.Body.String())
	}
	var created map[string]string
	if err := json.Unmarshal(w.Body.Bytes(), &created); err != nil {
		t.Fatalf("create json: %v", err)
	}
	id := created["note_id"]

	patch := func(body string) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPatch, "/notes/"+id, bytes.NewBufferString(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+token)
		r.ServeHTTP(rec, req)
		return rec
	}

	// Reemplazar etiquetas sin enviar título/contenido.
	w2 := patch(`{"tags":["#Cálculo","Álgebra"]}`)
	if w2.Code != http.StatusOK {
		t.Fatalf("patch tags: expected 200, got %d body %s", w2.Code, w2.Body.String())
	}
	var resp struct {
		Version int64    `json:"version"`
		Tags    []string `json:"tags"`
	}
	if err := json.Unmarshal(w2.Body.Bytes(), &resp); err != nil {
		t.Fatalf("patch json: %v", err)
	}
	if resp.Version != 2 || len(resp.Tags) != 2 || resp.Tags[0] != "cálculo" || resp.Tags[1] != "álgebra" {
		t.Fatalf("respuesta patch inesperada: %+v", resp)
	}

	getTags := func() []string {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodGet, "/notes/"+id, nil)
		req.Header.Set("Authorization", "Bearer "+token)
		r.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("get: expected 200, got %d body %s", rec.Code, rec.Body.String())
		}
		var payload struct {
			Tags []string `json:"tags"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
			t.Fatalf("get json: %v", err)
		}
		return payload.Tags
	}
	if tags := getTags(); len(tags) != 2 || tags[0] != "cálculo" || tags[1] != "álgebra" {
		t.Fatalf("GET tras PATCH devolvió %#v", tags)
	}

	// Array vacío quita todas las etiquetas.
	w3 := patch(`{"tags":[]}`)
	if w3.Code != http.StatusOK {
		t.Fatalf("clear tags: expected 200, got %d body %s", w3.Code, w3.Body.String())
	}
	if tags := getTags(); len(tags) != 0 {
		t.Fatalf("GET tras limpiar devolvió %#v", tags)
	}

	// Validaciones: etiqueta inválida y body sin campos.
	if w4 := patch(`{"tags":["etiqueta/inválida"]}`); w4.Code != http.StatusBadRequest {
		t.Fatalf("etiqueta inválida: expected 400, got %d body %s", w4.Code, w4.Body.String())
	}
	if w5 := patch(`{}`); w5.Code != http.StatusBadRequest {
		t.Fatalf("body vacío: expected 400, got %d body %s", w5.Code, w5.Body.String())
	}
}

func TestHandlerPatchTagsIdempotency(t *testing.T) {
	r, _, _, _ := setupRouter()
	userID := uuid.NewString()
	token := genToken(userID, "student")
	nid := createNoteHTTP(t, r, token, "Tags idem", "private", "v1")

	key := "patch-tags-idem-1"
	w1 := patchWithIdem(r, nid, token, `{"tags":["Cálculo","Álgebra"]}`, key)
	if w1.Code != http.StatusOK {
		t.Fatalf("primer patch tags esperaba 200, got %d %s", w1.Code, w1.Body.String())
	}
	var r1 struct {
		Version int64    `json:"version"`
		Tags    []string `json:"tags"`
	}
	if err := json.Unmarshal(w1.Body.Bytes(), &r1); err != nil {
		t.Fatalf("respuesta inválida: %v", err)
	}
	if r1.Version != 2 || len(r1.Tags) != 2 || r1.Tags[0] != "cálculo" || r1.Tags[1] != "álgebra" {
		t.Fatalf("respuesta inesperada: %+v", r1)
	}

	// Replay mismo body/clave: mismo resultado, sin incrementar versión otra vez.
	w2 := patchWithIdem(r, nid, token, `{"tags":["Cálculo","Álgebra"]}`, key)
	if w2.Code != http.StatusOK {
		t.Fatalf("replay patch tags esperaba 200, got %d %s", w2.Code, w2.Body.String())
	}
	var r2 struct {
		Version int64    `json:"version"`
		Tags    []string `json:"tags"`
	}
	if err := json.Unmarshal(w2.Body.Bytes(), &r2); err != nil {
		t.Fatalf("respuesta replay inválida: %v", err)
	}
	if r2.Version != 2 || len(r2.Tags) != 2 || r2.Tags[0] != "cálculo" || r2.Tags[1] != "álgebra" {
		t.Fatalf("replay inesperado: %+v", r2)
	}

	// Misma clave con tags vacíos, tags omitidos u otro body: 409, sin limpiar.
	if w3 := patchWithIdem(r, nid, token, `{"tags":[]}`, key); w3.Code != http.StatusConflict {
		t.Fatalf("misma clave con tags distintos esperaba 409, got %d %s", w3.Code, w3.Body.String())
	}
	if wOmit := patchWithIdem(r, nid, token, `{"title":"Tags idem"}`, key); wOmit.Code != http.StatusConflict {
		t.Fatalf("misma clave con tags omitidos esperaba 409, got %d %s", wOmit.Code, wOmit.Body.String())
	}
	wGet := doReq(r, http.MethodGet, "/notes/"+nid, token, "")
	var got struct {
		Tags []string `json:"tags"`
	}
	if err := json.Unmarshal(wGet.Body.Bytes(), &got); err != nil {
		t.Fatalf("respuesta get inválida: %v", err)
	}
	if len(got.Tags) != 2 || got.Tags[0] != "cálculo" || got.Tags[1] != "álgebra" {
		t.Fatalf("el conflicto no debe mutar etiquetas: %#v", got.Tags)
	}

	// Otra clave con [] limpia todas las etiquetas.
	w4 := patchWithIdem(r, nid, token, `{"tags":[]}`, "patch-tags-idem-2")
	if w4.Code != http.StatusOK {
		t.Fatalf("limpiar tags esperaba 200, got %d %s", w4.Code, w4.Body.String())
	}
	wGet = doReq(r, http.MethodGet, "/notes/"+nid, token, "")
	got.Tags = nil
	if err := json.Unmarshal(wGet.Body.Bytes(), &got); err != nil {
		t.Fatalf("respuesta get inválida: %v", err)
	}
	if len(got.Tags) != 0 {
		t.Fatalf("GET tras limpiar devolvió %#v", got.Tags)
	}
}
