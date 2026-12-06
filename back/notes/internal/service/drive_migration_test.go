package service

import (
	"context"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/drive"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

func newMigrationTestService() (
	*NoteService,
	*drive.MockClient,
	*MemoryDriveLocationStore,
	*MemoryDriveAccountResolver,
	*MemoryAttachmentStore,
	*MemorySocialResolver,
) {
	svc, driveMock, _, attStore, _, _, _, social := newTestService()
	md := NewMemoryMemberDirectory()
	svc.SetMemberDirectory(md)
	locStore := NewMemoryDriveLocationStore()
	acctResolver := NewMemoryDriveAccountResolver()
	svc.SetDriveLocationStore(locStore)
	svc.SetDriveAccountResolver(acctResolver)
	return svc, driveMock, locStore, acctResolver, attStore, social
}

func TestDriveAccountMigrationABAndReconcile(t *testing.T) {
	svc, driveMock, _, acctResolver, attStore, social := newMigrationTestService()
	ctx := context.Background()
	owner := uuid.NewString()
	groupID := uuid.NewString()
	social.AddAdmin(owner, groupID)
	svc.SetDriveEmailDirectory(&fakeDriveEmails{
		byGroup: map[string][]string{groupID: {"owner-a@gmail.com", "peer@gmail.com"}},
	})

	// Conectar cuenta A.
	acctResolver.SetEmail(owner, "owner-a@gmail.com")
	driveMock.SetActiveAccount(owner, "owner-a@gmail.com")

	note, err := svc.Create(ctx, owner, "Apunte A", nil, "private", stringPtr("inicial"), "")
	if err != nil {
		t.Fatalf("create note: %v", err)
	}
	origNoteFileID := *note.ExternalFileID

	attInline, err := svc.AddAttachment(ctx, owner, note.ID, "foto.png", "image/png", []byte("png-data"), true)
	if err != nil {
		t.Fatalf("add inline att: %v", err)
	}
	attFile, err := svc.AddAttachment(ctx, owner, note.ID, "guia.pdf", "application/pdf", []byte("%PDF-1.4"), false)
	if err != nil {
		t.Fatalf("add non-inline att: %v", err)
	}
	origInlineFileID := attInline.ExternalFileID
	origNonInlineFileID := attFile.ExternalFileID

	body := "Ver ![foto](attachment:" + attInline.ID + ")"
	if _, err := svc.Update(ctx, owner, note.ID, stringPtr("Apunte A"), stringPtr("private"), &body, ""); err != nil {
		t.Fatalf("update note with inline ref: %v", err)
	}
	if _, err := svc.Share(ctx, owner, note.ID, groupID, "restricted"); err != nil {
		t.Fatalf("share restricted: %v", err)
	}

	// Cambiar a cuenta Drive B sin haber migrado aun los adjuntos.
	acctResolver.SetEmail(owner, "owner-b@gmail.com")
	driveMock.SetActiveAccount(owner, "owner-b@gmail.com")

	// Migrar contenido de la nota a B.
	updatedNote, err := svc.Update(ctx, owner, note.ID, stringPtr("Apunte A"), stringPtr("private"), &body, "")
	if err != nil {
		t.Fatalf("migrate note to B: %v", err)
	}
	if updatedNote.ExternalFileID == nil || *updatedNote.ExternalFileID == "" || *updatedNote.ExternalFileID == origNoteFileID {
		t.Fatalf("la nota debe obtener un fileID nuevo en B; got=%v orig=%s", updatedNote.ExternalFileID, origNoteFileID)
	}
	newNoteFileID := *updatedNote.ExternalFileID

	// Los permisos del share existente deben haberse aplicado al archivo nuevo en B.
	if !driveMock.HasPermission(newNoteFileID, "peer@gmail.com") {
		t.Fatalf("el archivo migrado en B %s no recibio permiso para peer@gmail.com", newNoteFileID)
	}

	// Ejecutar ReconcileDriveDeletions ANTES de migrar los adjuntos:
	// no debe borrar ni los adjuntos en A ni la referencia Markdown en B.
	sum, err := svc.ReconcileDriveDeletions(ctx, owner)
	if err != nil {
		t.Fatalf("reconcile on B before attachment migration: %v", err)
	}
	if sum.RemovedNotes != 0 || sum.RemovedAttachments != 0 {
		t.Fatalf("reconcile no debe eliminar entidades de cuenta A; summary=%+v", sum)
	}
	gotAtts, err := attStore.ListByNote(ctx, note.ID)
	if err != nil || len(gotAtts) != 2 {
		t.Fatalf("esperaba 2 adjuntos intactos, got %d (err=%v)", len(gotAtts), err)
	}
	gotContent, err := driveMock.GetFileContent(ctx, owner, newNoteFileID)
	if err != nil || !strings.Contains(gotContent, "attachment:"+attInline.ID) {
		t.Fatalf("contenido en B no debe perder referencia del adjunto: %q (err=%v)", gotContent, err)
	}

	// Migrar adjunto inline y adjunto suelto preservando sus UUID originales.
	migratedInline, err := svc.AddAttachmentWithID(ctx, owner, note.ID, attInline.ID, "foto.png", "image/png", []byte("png-data"), true)
	if err != nil {
		t.Fatalf("migrate inline att to B: %v", err)
	}
	if migratedInline.ID != attInline.ID || migratedInline.ExternalFileID == origInlineFileID {
		t.Fatalf("inline migrado invalido: %+v (orig=%s)", migratedInline, origInlineFileID)
	}
	migratedNonInline, err := svc.AddAttachmentWithID(ctx, owner, note.ID, attFile.ID, "guia.pdf", "application/pdf", []byte("%PDF-1.4"), false)
	if err != nil {
		t.Fatalf("migrate non-inline att to B: %v", err)
	}
	if migratedNonInline.ID != attFile.ID || migratedNonInline.ExternalFileID == origNonInlineFileID {
		t.Fatalf("non-inline migrado invalido: %+v (orig=%s)", migratedNonInline, origNonInlineFileID)
	}

	// Ambos adjuntos deben ser descargables desde B y tener permisos de grupo aplicados.
	data, _, _, err := svc.GetAttachmentContent(ctx, owner, note.ID, attFile.ID)
	if err != nil || string(data) != "%PDF-1.4" {
		t.Fatalf("descarga del adjunto suelto en B fallo: err=%v len=%d", err, len(data))
	}
	if !driveMock.HasPermission(migratedInline.ExternalFileID, "peer@gmail.com") {
		t.Fatalf("adjunto inline en B debe tener permiso peer@gmail.com")
	}
	if !driveMock.HasPermission(migratedNonInline.ExternalFileID, "peer@gmail.com") {
		t.Fatalf("adjunto no-inline en B debe tener permiso peer@gmail.com")
	}
}

func TestDriveAccountCycleABCA_NoDuplicates_AndLegacyAdoption(t *testing.T) {
	svc, driveMock, locStore, acctResolver, _, _ := newMigrationTestService()
	ctx := context.Background()
	owner := uuid.NewString()

	// Simular nota + adjunto legacy en cuenta A ANTES de que driveLocations los rastreara:
	// subimos el archivo raw a Drive A sin appProperty notes_attachment_id y registramos
	// drive_locations deshabilitado temporalmente, luego hacemos una lectura (Get +
	// GetAttachmentContent) como haria la app antes de desconectar A.
	acctResolver.SetEmail(owner, "a@gmail.com")
	driveMock.SetActiveAccount(owner, "a@gmail.com")
	svc.SetDriveLocationStore(nil)

	note, err := svc.Create(ctx, owner, "Apunte Legacy", nil, "private", stringPtr("cuerpo A"), "")
	if err != nil {
		t.Fatalf("create note on A: %v", err)
	}
	origNoteFileID := *note.ExternalFileID

	// Adjunto moderno con UUID + notes_attachment_id y adjunto legacy sin driveLocations previo.
	attTagged, err := svc.AddAttachment(ctx, owner, note.ID, "tagged.png", "image/png", []byte("tag"), true)
	if err != nil {
		t.Fatalf("add tagged att: %v", err)
	}
	origTaggedFileID := attTagged.ExternalFileID

	// Adjunto creado por la ruta UploadAttachment (sin notes_attachment_id en Drive).
	legacyExtID, legacyURL, err := driveMock.UploadAttachment(ctx, owner, note.ID, "legacy.pdf", "application/pdf", []byte("legacy-pdf"), false)
	if err != nil {
		t.Fatalf("raw upload legacy att: %v", err)
	}
	legacySize := 10
	attLegacy, err := svc.attachments.Create(ctx, note.ID, legacyExtID, legacyURL, "application/pdf", stringPtr("legacy.pdf"), &legacySize, false)
	if err != nil {
		t.Fatalf("create legacy att metadata: %v", err)
	}

	// Activar driveLocations y hacer la lectura de backup previo a desconectar A.
	svc.SetDriveLocationStore(locStore)
	if _, err := svc.Get(ctx, owner, note.ID); err != nil {
		t.Fatalf("Get note for backup: %v", err)
	}
	if _, _, _, err := svc.GetAttachmentContent(ctx, owner, note.ID, attLegacy.ID); err != nil {
		t.Fatalf("GetAttachmentContent legacy for backup: %v", err)
	}
	if loc, err := locStore.GetCurrent(ctx, model.DriveEntityAttachment, attLegacy.ID); err != nil || loc == nil || loc.ExternalFileID != legacyExtID {
		t.Fatalf("GetAttachmentContent debe registrar drive_location lazy para legacy: %+v err=%v", loc, err)
	}

	// Contar archivos totales tras crear/respaldar en A: 1 nota + 2 adjuntos = 3.
	if got := driveMock.FileCount(); got != 3 {
		t.Fatalf("esperaba 3 archivos en A, got %d", got)
	}

	body := "Contenido migrado ![img](attachment:" + attTagged.ID + ")"
	// Ciclo A -> B -> C.
	for _, acct := range []string{"b@gmail.com", "c@gmail.com"} {
		acctResolver.SetEmail(owner, acct)
		driveMock.SetActiveAccount(owner, acct)

		if _, err := svc.Update(ctx, owner, note.ID, stringPtr("Apunte Legacy"), stringPtr("private"), &body, ""); err != nil {
			t.Fatalf("update on %s: %v", acct, err)
		}
		if _, err := svc.AddAttachmentWithID(ctx, owner, note.ID, attTagged.ID, "tagged.png", "image/png", []byte("tag"), true); err != nil {
			t.Fatalf("tagged att on %s: %v", acct, err)
		}
		if _, err := svc.AddAttachmentWithID(ctx, owner, note.ID, attLegacy.ID, "legacy.pdf", "application/pdf", []byte("legacy-pdf"), false); err != nil {
			t.Fatalf("legacy att on %s: %v", acct, err)
		}
	}
	// A(3) + B(3) + C(3) = 9 archivos en el mock multi-cuenta.
	if got := driveMock.FileCount(); got != 9 {
		t.Fatalf("esperaba 9 archivos tras A->B->C, got %d", got)
	}

	// Regresar a la cuenta A: debe readoptar los 3 archivos originales sin crear duplicados.
	acctResolver.SetEmail(owner, "a@gmail.com")
	driveMock.SetActiveAccount(owner, "a@gmail.com")

	reAdoptedNote, err := svc.Update(ctx, owner, note.ID, stringPtr("Apunte Legacy"), stringPtr("private"), &body, "")
	if err != nil {
		t.Fatalf("update back on A: %v", err)
	}
	if reAdoptedNote.ExternalFileID == nil || *reAdoptedNote.ExternalFileID != origNoteFileID {
		t.Fatalf("al volver a A debe reusar fileID %s, got %v", origNoteFileID, reAdoptedNote.ExternalFileID)
	}
	reTagged, err := svc.AddAttachmentWithID(ctx, owner, note.ID, attTagged.ID, "tagged.png", "image/png", []byte("tag"), true)
	if err != nil {
		t.Fatalf("tagged back on A: %v", err)
	}
	if reTagged.ExternalFileID != origTaggedFileID {
		t.Fatalf("tagged debe reusar fileID %s en A, got %s", origTaggedFileID, reTagged.ExternalFileID)
	}
	reLegacy, err := svc.AddAttachmentWithID(ctx, owner, note.ID, attLegacy.ID, "legacy.pdf", "application/pdf", []byte("legacy-pdf"), false)
	if err != nil {
		t.Fatalf("legacy back on A: %v", err)
	}
	if reLegacy.ExternalFileID != legacyExtID {
		t.Fatalf("legacy debe reusar fileID %s en A, got %s", legacyExtID, reLegacy.ExternalFileID)
	}
	if got := driveMock.FileCount(); got != 9 {
		t.Fatalf("regresar a A NO debe crear archivos duplicados; FileCount=%d want 9", got)
	}
}
