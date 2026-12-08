package service

import (
	"context"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

func TestCreatePublicShareLinkFreezesSnapshot(t *testing.T) {
	svc, _, _, _, _, _, _, _ := newTestService()
	svc.SetPublicSnapshotStore(NewMemoryPublicSnapshotStore())
	svc.SetPublicViewerBaseURL("https://viewer.example/")
	ctx := context.Background()
	author := uuid.NewString()

	note, err := svc.Create(ctx, author, "Original", nil, "public", stringPtr("# Contenido original"), "")
	if err != nil {
		t.Fatalf("create: %v", err)
	}
	att, err := svc.AddAttachment(ctx, author, note.ID, "foto.png", "image/png", []byte("png-data"), true)
	if err != nil {
		t.Fatalf("attachment: %v", err)
	}
	link, err := svc.CreatePublicShareLink(ctx, author, note.ID)
	if err != nil {
		t.Fatalf("share link: %v", err)
	}
	if len(link.Token) < 32 {
		t.Fatalf("token debe ser largo e impredecible: %q", link.Token)
	}
	if link.URL != "https://viewer.example/n/"+link.Token {
		t.Fatalf("url=%q", link.URL)
	}

	snap, err := svc.GetPublicSnapshot(ctx, link.Token)
	if err != nil {
		t.Fatalf("get snapshot: %v", err)
	}
	if snap.Title != "Original" || !strings.Contains(snap.Content, "Contenido original") {
		t.Fatalf("snapshot inesperado: %+v", snap)
	}
	if len(snap.Attachments) != 1 {
		t.Fatalf("esperaba 1 adjunto, got %d", len(snap.Attachments))
	}
	if snap.Attachments[0].ID != att.ID || !strings.HasPrefix(snap.Attachments[0].DataURL, "data:image/png;base64,") {
		t.Fatalf("adjunto no embebido: %+v", snap.Attachments[0])
	}

	if _, err := svc.Update(ctx, author, note.ID, stringPtr("Renombrada"), stringPtr("private"), nil, ""); err != nil {
		t.Fatalf("update: %v", err)
	}
	frozen, err := svc.GetPublicSnapshot(ctx, link.Token)
	if err != nil {
		t.Fatalf("snapshot debe sobrevivir al cambio de privacidad: %v", err)
	}
	if frozen.Title != "Original" || !strings.Contains(frozen.Content, "Contenido original") {
		t.Fatalf("el snapshot no debe cambiar: %+v", frozen)
	}
}

func TestCreatePublicShareLinkRejectsPrivateAndNonOwner(t *testing.T) {
	svc, _, _, _, _, _, _, _ := newTestService()
	svc.SetPublicSnapshotStore(NewMemoryPublicSnapshotStore())
	ctx := context.Background()
	author := uuid.NewString()
	other := uuid.NewString()

	privateNote, err := svc.Create(ctx, author, "Privada", nil, "private", stringPtr("x"), "")
	if err != nil {
		t.Fatalf("create private: %v", err)
	}
	if _, err := svc.CreatePublicShareLink(ctx, author, privateNote.ID); err == nil {
		t.Fatal("una nota privada no debe poder compartirse")
	} else if code := serviceCode(t, err); code != utils.ErrNoteNotPublic {
		t.Fatalf("code=%q, want %q", code, utils.ErrNoteNotPublic)
	}

	publicNote, err := svc.Create(ctx, author, "Publica", nil, "public", stringPtr("x"), "")
	if err != nil {
		t.Fatalf("create public: %v", err)
	}
	if _, err := svc.CreatePublicShareLink(ctx, other, publicNote.ID); err == nil {
		t.Fatal("solo el autor debe poder crear el enlace")
	} else if code := serviceCode(t, err); code != utils.ErrForbidden {
		t.Fatalf("code=%q, want %q", code, utils.ErrForbidden)
	}
}

func TestGetPublicSnapshotMissing(t *testing.T) {
	svc, _, _, _, _, _, _, _ := newTestService()
	svc.SetPublicSnapshotStore(NewMemoryPublicSnapshotStore())
	if _, err := svc.GetPublicSnapshot(context.Background(), strings.Repeat("a", 43)); err == nil {
		t.Fatal("token inexistente debe ser 404")
	} else if code := serviceCode(t, err); code != utils.ErrNotFound {
		t.Fatalf("code=%q", code)
	}
}
