package service

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

type fakeAuthorPublicIDs struct {
	codes map[string]string
	err   error
	calls int
}

func (f *fakeAuthorPublicIDs) LookupPublicIDs(_ context.Context, ids []string) (map[string]string, error) {
	f.calls++
	if f.err != nil {
		return nil, f.err
	}
	out := map[string]string{}
	for _, id := range ids {
		if c, ok := f.codes[id]; ok {
			out[id] = c
		}
	}
	return out, nil
}

// Guardados y públicos muestran el código público del autor (una llamada a
// Identity por página) y nunca el UUID como sustituto.
func TestAuthorPublicID_GuardadosYPublicos(t *testing.T) {
	svc, _, _, _, _, _, _, _ := newTestService()
	ctx := context.Background()
	me, ana, beto := uuid.NewString(), uuid.NewString(), uuid.NewString()
	fake := &fakeAuthorPublicIDs{codes: map[string]string{ana: "A8KP92MQWX7R"}}
	svc.SetAuthorPublicIDResolver(fake)

	n1, err := svc.Create(ctx, ana, "De Ana", nil, "public", stringPtr("x"), "")
	if err != nil {
		t.Fatal(err)
	}
	n2, err := svc.Create(ctx, beto, "De Beto", nil, "public", stringPtr("x"), "")
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{n1.ID, n2.ID} {
		if _, err := svc.Save(ctx, me, id); err != nil {
			t.Fatal(err)
		}
	}

	fake.calls = 0
	saved, _, err := svc.ListSaved(ctx, me, SavedFilter{}, "", 0)
	if err != nil {
		t.Fatal(err)
	}
	if fake.calls != 1 {
		t.Fatalf("debe resolver los autores en una sola llamada, hubo %d", fake.calls)
	}
	byAuthor := map[string]string{}
	for _, v := range saved {
		byAuthor[v.AuthorID] = v.AuthorPublicID
	}
	if byAuthor[ana] != "a8kp92mqwx7r" {
		t.Fatalf("código público de Ana (normalizado): %q", byAuthor[ana])
	}
	if byAuthor[beto] != "" {
		t.Fatalf("sin código debe quedar vacío, nunca el UUID: %q", byAuthor[beto])
	}

	fake.calls = 0
	pub, _, err := svc.ListPublic(ctx, me, "", "", "", "", 0)
	if err != nil {
		t.Fatal(err)
	}
	if fake.calls != 1 {
		t.Fatalf("públicos: una sola llamada por página, hubo %d", fake.calls)
	}
	for _, v := range pub {
		if v.UserID == ana && v.AuthorPublicID != "a8kp92mqwx7r" {
			t.Fatalf("público de Ana sin código: %+v", v)
		}
		if strings.Contains(v.AuthorPublicID, "-") {
			t.Fatalf("author_public_id con forma de UUID: %q", v.AuthorPublicID)
		}
	}
}

// Identity caído: los listados siguen funcionando sin author_public_id.
func TestAuthorPublicID_IdentityCaido_Degrada(t *testing.T) {
	svc, _, _, _, _, _, _, _ := newTestService()
	ctx := context.Background()
	me, ana := uuid.NewString(), uuid.NewString()
	svc.SetAuthorPublicIDResolver(&fakeAuthorPublicIDs{err: errors.New("caído")})
	n, err := svc.Create(ctx, ana, "De Ana", nil, "public", stringPtr("x"), "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Save(ctx, me, n.ID); err != nil {
		t.Fatal(err)
	}
	saved, _, err := svc.ListSaved(ctx, me, SavedFilter{}, "", 0)
	if err != nil || len(saved) != 1 || saved[0].AuthorPublicID != "" {
		t.Fatalf("debe degradar sin código: %+v, %v", saved, err)
	}
	pub, _, err := svc.ListPublic(ctx, me, "", "", "", "", 0)
	if err != nil || len(pub) != 1 || pub[0].AuthorPublicID != "" {
		t.Fatalf("debe degradar sin código: %+v, %v", pub, err)
	}
}

type fakeAuthorPublicProfiles struct {
	profiles map[string]model.AuthorPublicProfile
	err      error
	calls    int
	gotIDs   [][]string
}

func (f *fakeAuthorPublicProfiles) LookupPublicProfiles(_ context.Context, ids []string) (map[string]model.AuthorPublicProfile, error) {
	f.calls++
	f.gotIDs = append(f.gotIDs, append([]string(nil), ids...))
	if f.err != nil {
		return nil, f.err
	}
	out := map[string]model.AuthorPublicProfile{}
	for _, id := range ids {
		if p, ok := f.profiles[id]; ok {
			out[id] = p
		}
	}
	// Incluye un perfil no solicitado para comprobar que se descarta.
	out["unrequested"] = model.AuthorPublicProfile{
		PublicID: "a8kp92mqwx7r", DisplayName: "Intruso", PhotoURL: "data:image/png;base64,AAAA",
	}
	return out, nil
}

// GroupNoteAuthorProfiles resuelve el perfil público de los autores en UNA
// llamada por página, normaliza/acota los campos y descarta datos peligrosos.
func TestAuthorPublicProfiles_SanitizaYBatchea(t *testing.T) {
	svc, _, _, _, _, _, _, _ := newTestService()
	ctx := context.Background()
	ana, beto, carla := uuid.NewString(), uuid.NewString(), uuid.NewString()
	validPhoto := "data:image/png;base64,AAAA"
	fake := &fakeAuthorPublicProfiles{profiles: map[string]model.AuthorPublicProfile{
		ana: {
			PublicID:    " A8KP92MQWX7R ",
			DisplayName: "  Ana  ",
			PhotoURL:    "  " + validPhoto + "  ",
		},
		beto: {
			PublicID:    "no-es-id",
			DisplayName: strings.Repeat("x", 101),
			PhotoURL:    "https://remote.example/photo.png",
		},
		carla: {
			PublicID:    "c8kp92mqwx7s",
			DisplayName: "Carla",
			PhotoURL:    "data:image/png;base64," + strings.Repeat("A", 120001),
		},
	}}
	svc.SetAuthorPublicProfileResolver(fake)
	pairs := []GroupNote{
		{Note: &model.Note{UserID: ana}},
		{Note: &model.Note{UserID: ana}},
		{Note: &model.Note{UserID: beto}},
		{Note: &model.Note{UserID: carla}},
		{Note: &model.Note{UserID: "no-uuid"}},
		{Note: &model.Note{UserID: ""}},
		{Note: nil},
	}
	got := svc.GroupNoteAuthorProfiles(ctx, pairs)
	if fake.calls != 1 {
		t.Fatalf("debe resolver los perfiles en una sola llamada, hubo %d", fake.calls)
	}
	if len(fake.gotIDs) != 1 || len(fake.gotIDs[0]) != 3 {
		t.Fatalf("ids consultados inesperados: %+v", fake.gotIDs)
	}
	if p, ok := got[ana]; !ok || p.PublicID != "a8kp92mqwx7r" || p.DisplayName != "Ana" || p.PhotoURL != validPhoto {
		t.Fatalf("perfil de Ana mal normalizado: %+v (ok=%v)", p, ok)
	}
	if _, ok := got[beto]; ok {
		t.Fatalf("perfil de Beto con todos los campos inválidos debe omitirse: %+v", got)
	}
	if p, ok := got[carla]; !ok || p.PublicID != "c8kp92mqwx7s" || p.DisplayName != "Carla" || p.PhotoURL != "" {
		t.Fatalf("foto >120000 debe descartarse conservando campos válidos: %+v (ok=%v)", p, ok)
	}
	if _, ok := got["unrequested"]; ok {
		t.Fatalf("perfil no solicitado debe descartarse: %+v", got)
	}
	if len(got) != 2 {
		t.Fatalf("solo deben mapearse Ana y Carla: %+v", got)
	}
}

func TestAuthorPublicProfiles_NilEmptyYErrorDegradan(t *testing.T) {
	svc, _, _, _, _, _, _, _ := newTestService()
	ctx := context.Background()
	author := uuid.NewString()
	pairs := []GroupNote{{Note: &model.Note{UserID: author}}}
	if got := svc.GroupNoteAuthorProfiles(ctx, pairs); len(got) != 0 {
		t.Fatalf("sin resolver debe devolver vacío: %+v", got)
	}
	if got := svc.GroupNoteAuthorProfiles(ctx, nil); len(got) != 0 {
		t.Fatalf("sin pares debe devolver vacío: %+v", got)
	}
	svc.SetAuthorPublicProfileResolver(&fakeAuthorPublicProfiles{err: errors.New("identity caído")})
	if got := svc.GroupNoteAuthorProfiles(ctx, pairs); len(got) != 0 {
		t.Fatalf("Identity caído debe degradar sin error: %+v", got)
	}
	bad := &fakeAuthorPublicProfiles{}
	svc.SetAuthorPublicProfileResolver(bad)
	if got := svc.GroupNoteAuthorProfiles(ctx, []GroupNote{{Note: &model.Note{UserID: "not-uuid"}}}); len(got) != 0 || bad.calls != 0 {
		t.Fatalf("UUID inválido no debe llamar a Identity: %+v calls=%d", got, bad.calls)
	}
}
