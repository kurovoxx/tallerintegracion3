package service

import (
	"strings"
	"testing"

	"github.com/google/uuid"
)

func TestGroupNoteLinkURL(t *testing.T) {
	id := uuid.NewString()
	svc := &NoteService{}

	if got := svc.GroupNoteLinkURL(id); got != "" {
		t.Fatalf("sin origen configurado debe devolver vacío, got %q", got)
	}

	svc.SetPublicAppURL("  https://sigma.test///  ")
	if got, want := svc.GroupNoteLinkURL(strings.ToUpper(id)), "https://sigma.test/notes/"+id; got != want {
		t.Fatalf("link = %q; want %q", got, want)
	}
	if got := svc.GroupNoteLinkURL("no-es-uuid"); got != "" {
		t.Fatalf("UUID inválido debe devolver vacío, got %q", got)
	}
	sinGuiones := strings.ReplaceAll(id, "-", "")
	if got := svc.GroupNoteLinkURL(sinGuiones); got != "" {
		t.Fatalf("UUID no canónico debe devolver vacío, got %q", got)
	}

	for _, bad := range []string{
		"sigma.test",
		"ftp://sigma.test",
		"https://sigma.test/subpath",
		"https://sigma.test/?x=1",
		"https://user:pass@sigma.test",
	} {
		svc.SetPublicAppURL(bad)
		if got := svc.GroupNoteLinkURL(id); got != "" {
			t.Fatalf("origen inválido %q no debe generar enlace, got %q", bad, got)
		}
	}
}
