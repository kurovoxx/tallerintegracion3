package service

import (
	"context"
	"errors"
	"strings"
	"sync"
	"testing"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/drive"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

// revokeCall registra una revocación que llegó al cliente Drive envuelto.
type revokeCall struct {
	OwnerUserID  string
	FileID       string
	PermissionID string
	Email        string
}

// recordingRevokeDrive envuelve *drive.MockClient para observar si el servicio
// revoca por permission ID o por correo Google, y para inyectar fallos por
// principal. El resto de operaciones delega en el mock.
type recordingRevokeDrive struct {
	*drive.MockClient

	mu          sync.Mutex
	idCalls     []revokeCall
	emailCalls  []revokeCall
	idErrs      map[string]error
	emailErrs   map[string]error
	idCounts    map[string]int
	emailCounts map[string]int
}

func newRecordingRevokeDrive(m *drive.MockClient) *recordingRevokeDrive {
	return &recordingRevokeDrive{
		MockClient:  m,
		idErrs:      map[string]error{},
		emailErrs:   map[string]error{},
		idCounts:    map[string]int{},
		emailCounts: map[string]int{},
	}
}

func (r *recordingRevokeDrive) RevokePermissionByID(ctx context.Context, ownerUserID, fileID, permissionID string) error {
	r.mu.Lock()
	r.idCalls = append(r.idCalls, revokeCall{OwnerUserID: ownerUserID, FileID: fileID, PermissionID: permissionID})
	r.idCounts[permissionID]++
	err := r.idErrs[permissionID]
	r.mu.Unlock()
	if err != nil {
		return err
	}
	return r.MockClient.RevokePermissionByID(ctx, ownerUserID, fileID, permissionID)
}

func (r *recordingRevokeDrive) RevokePermission(ctx context.Context, ownerUserID, fileID, granteeEmail string) error {
	key := normalizeEmailKey(granteeEmail)
	r.mu.Lock()
	r.emailCalls = append(r.emailCalls, revokeCall{OwnerUserID: ownerUserID, FileID: fileID, Email: granteeEmail})
	r.emailCounts[key]++
	err := r.emailErrs[key]
	r.mu.Unlock()
	if err != nil {
		return err
	}
	return r.MockClient.RevokePermission(ctx, ownerUserID, fileID, granteeEmail)
}

func (r *recordingRevokeDrive) setIDError(permissionID string, err error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if err == nil {
		delete(r.idErrs, permissionID)
		return
	}
	r.idErrs[permissionID] = err
}

func (r *recordingRevokeDrive) setEmailError(email string, err error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	key := normalizeEmailKey(email)
	if err == nil {
		delete(r.emailErrs, key)
		return
	}
	r.emailErrs[key] = err
}

func (r *recordingRevokeDrive) idCallSnapshot() []revokeCall {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]revokeCall(nil), r.idCalls...)
}

func (r *recordingRevokeDrive) emailCallSnapshot() []revokeCall {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]revokeCall(nil), r.emailCalls...)
}

func normalizeEmailKey(email string) string {
	return strings.ToLower(strings.TrimSpace(email))
}

func newRevokeTestService() (*NoteService, *drive.MockClient, *recordingRevokeDrive, *MemoryMemberDirectory, *MemorySocialResolver) {
	svc, d, md, social := newRestrictedService()
	rec := newRecordingRevokeDrive(d)
	svc.drive = rec
	return svc, d, rec, md, social
}

func removeSocialMember(social *MemorySocialResolver, userID, groupID string) {
	social.mu.Lock()
	defer social.mu.Unlock()
	delete(social.members, userID+":"+groupID)
}

func managedRowByKey(t *testing.T, svc *NoteService, noteID, principalType, principalKey string) *model.DriveManagedPermission {
	t.Helper()
	rows, err := svc.shared.ListManagedPermissions(context.Background(), noteID)
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range rows {
		if row.NoteID == noteID && row.PrincipalType == principalType && row.PrincipalKey == principalKey {
			return row
		}
	}
	return nil
}

func overwriteStoredPermissionID(t *testing.T, svc *NoteService, noteID, fileID, email, permissionID string) {
	t.Helper()
	row := managedRowByKey(t, svc, noteID, model.PermissionPrincipalEmail, email)
	if row == nil {
		t.Fatalf("no existe fila gestionada para %s en nota %s", email, noteID)
	}
	if _, err := svc.shared.UpsertManagedPermission(context.Background(), &model.DriveManagedPermission{
		NoteID:            noteID,
		ExternalFileID:    fileID,
		PrincipalType:     model.PermissionPrincipalEmail,
		PrincipalKey:      email,
		DrivePermissionID: stringPtr(permissionID),
		Role:              row.Role,
		SyncStatus:        model.PermissionSyncInSync,
	}); err != nil {
		t.Fatal(err)
	}
}

func newOwnerExcludedDriveDirectory(groupID, ownerID, ownerGoogle string, memberGoogle ...string) *fakeDriveEmailsWithOwner {
	emails := []string{ownerGoogle}
	emails = append(emails, memberGoogle...)
	return &fakeDriveEmailsWithOwner{
		fakeDriveEmails: &fakeDriveEmails{
			byGroup: map[string][]string{groupID: emails},
			without: map[string]int{},
		},
		connected: map[string]string{ownerID: ownerGoogle},
	}
}

func createPrivateNote(t *testing.T, svc *NoteService, owner string) *model.Note {
	t.Helper()
	n, err := svc.Create(context.Background(), owner, "apunte", nil, "private", stringPtr("# contenido"), "")
	if err != nil {
		t.Fatal(err)
	}
	return n
}

// TestRevokePrefersStoredPermissionIDAndProtectsOwnerAndPeers: al salir un
// integrante, la revocación usa el drive_permission_id persistido (sin listar
// el ACL por correo), no toca al autor ni a otros miembros vigentes y elimina
// la fila local al converger.
func TestRevokePrefersStoredPermissionIDAndProtectsOwnerAndPeers(t *testing.T) {
	svc, d, rec, md, social := newRevokeTestService()
	ctx := context.Background()
	owner, memberA, memberB, group := uuid.NewString(), uuid.NewString(), uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)
	social.AddMember(memberA, group)
	social.AddMember(memberB, group)
	md.SetEmails(group, []string{"owner@app.test", "a@app.test", "b@app.test"})

	dir := newOwnerExcludedDriveDirectory(group, owner, "owner-google@gmail.com", "a-google@gmail.com", "b-google@gmail.com")
	svc.SetDriveEmailDirectory(dir)

	n := createPrivateNote(t, svc, owner)
	sh, err := svc.Share(ctx, owner, n.ID, group, "restricted")
	if err != nil {
		t.Fatalf("share restricted: %v", err)
	}
	if sh.PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share inicial in_sync: %+v", sh)
	}
	rowA := managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "a-google@gmail.com")
	if rowA == nil || rowA.DrivePermissionID == nil || *rowA.DrivePermissionID == "" {
		t.Fatalf("fila de a-google debe persistir permission ID: %+v", rowA)
	}
	storedA := *rowA.DrivePermissionID
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "owner-google@gmail.com") != nil {
		t.Fatal("el autor no debe tener fila gestionada en su propio archivo")
	}

	// memberA deja el grupo (misma reconciliación usada por leave/kick/ban).
	dir.byGroup[group] = []string{"owner-google@gmail.com", "b-google@gmail.com"}
	removeSocialMember(social, memberA, group)

	if err := svc.ReconcileGroupPermissions(ctx, group); err != nil {
		t.Fatalf("reconcile baja: %v", err)
	}
	idCalls := rec.idCallSnapshot()
	emailCalls := rec.emailCallSnapshot()
	if len(idCalls) != 1 || idCalls[0].PermissionID != storedA || idCalls[0].FileID != *n.ExternalFileID {
		t.Fatalf("revocación debe usar el permission ID persistido %q: %+v", storedA, idCalls)
	}
	if len(emailCalls) != 0 {
		t.Fatalf("no debe listar ACL por correo cuando hay permission ID: %+v", emailCalls)
	}
	if d.HasPermission(*n.ExternalFileID, "a-google@gmail.com") {
		t.Fatal("permiso del saliente debe revocarse en Drive")
	}
	if !d.HasPermission(*n.ExternalFileID, "b-google@gmail.com") {
		t.Fatal("el miembro vigente debe conservar su permiso")
	}
	if d.HasPermission(*n.ExternalFileID, "owner-google@gmail.com") {
		t.Fatal("el autor no es un permiso nominal gestionado")
	}
	for _, call := range d.RevokeCalls {
		if call.Email == "b-google@gmail.com" || call.Email == "owner-google@gmail.com" {
			t.Fatalf("no debe revocarse a otro miembro ni al autor: %+v", call)
		}
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "a-google@gmail.com") != nil {
		t.Fatal("fila del saliente debe eliminarse tras converger")
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "b-google@gmail.com") == nil {
		t.Fatal("fila del miembro vigente debe conservarse")
	}
	shares, _ := svc.shared.ListByNote(ctx, n.ID)
	if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share debe seguir in_sync: %+v", shares)
	}
}

// TestRevokeBlankIDFallsBackToStoredGoogleEmail: si la fila no tiene permission
// ID, la revocación busca por el correo Google almacenado en PrincipalKey y
// nunca usa el correo de registro en Sigma.
func TestRevokeBlankIDFallsBackToStoredGoogleEmail(t *testing.T) {
	svc, d, rec, md, social := newRevokeTestService()
	ctx := context.Background()
	owner, member, group := uuid.NewString(), uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)
	social.AddMember(member, group)
	md.SetEmails(group, []string{"owner@app.test", "member@app.test"})

	dir := newOwnerExcludedDriveDirectory(group, owner, "owner-google@gmail.com", "member-google@gmail.com")
	svc.SetDriveEmailDirectory(dir)

	n := createPrivateNote(t, svc, owner)
	if _, err := svc.Share(ctx, owner, n.ID, group, "restricted"); err != nil {
		t.Fatalf("share restricted: %v", err)
	}
	overwriteStoredPermissionID(t, svc, n.ID, *n.ExternalFileID, "member-google@gmail.com", "")

	dir.byGroup[group] = []string{"owner-google@gmail.com"}
	removeSocialMember(social, member, group)
	if err := svc.ReconcileGroupPermissions(ctx, group); err != nil {
		t.Fatalf("reconcile baja: %v", err)
	}
	if calls := rec.idCallSnapshot(); len(calls) != 0 {
		t.Fatalf("sin permission ID no se intenta revocar por ID: %+v", calls)
	}
	emailCalls := rec.emailCallSnapshot()
	if len(emailCalls) != 1 || emailCalls[0].Email != "member-google@gmail.com" {
		t.Fatalf("fallback debe revocar el correo Google almacenado: %+v", emailCalls)
	}
	if d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("permiso nominal debe revocarse por correo Google")
	}
	if d.HasPermission(*n.ExternalFileID, "member@app.test") {
		t.Fatal("nunca debe usarse el correo de registro Sigma para el ACL")
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com") != nil {
		t.Fatal("fila obsoleta debe eliminarse")
	}
}

// TestRevokeInvalidIDFallsBackToGoogleEmail: si Drive rechaza el permission ID
// guardado como inválido (400) o inexistente (404), se revoca por el correo
// Google guardado y la convergencia termina sin dejar fila pendiente.
func TestRevokeInvalidIDFallsBackToGoogleEmail(t *testing.T) {
	for _, code := range []int{400, 404} {
		t.Run(map[int]string{400: "400_invalid", 404: "404_missing"}[code], func(t *testing.T) {
			svc, d, rec, md, social := newRevokeTestService()
			ctx := context.Background()
			owner, member, group := uuid.NewString(), uuid.NewString(), uuid.NewString()
			social.AddAdmin(owner, group)
			social.AddMember(member, group)
			md.SetEmails(group, []string{"owner@app.test", "member@app.test"})

			dir := newOwnerExcludedDriveDirectory(group, owner, "owner-google@gmail.com", "member-google@gmail.com")
			svc.SetDriveEmailDirectory(dir)

			n := createPrivateNote(t, svc, owner)
			if _, err := svc.Share(ctx, owner, n.ID, group, "restricted"); err != nil {
				t.Fatalf("share restricted: %v", err)
			}
			const staleID = "stale-permission-id"
			overwriteStoredPermissionID(t, svc, n.ID, *n.ExternalFileID, "member-google@gmail.com", staleID)
			rec.setIDError(staleID, &drive.DriveError{Code: code, Message: "permission id rejected"})

			dir.byGroup[group] = []string{"owner-google@gmail.com"}
			removeSocialMember(social, member, group)
			if err := svc.ReconcileGroupPermissions(ctx, group); err != nil {
				t.Fatalf("reconcile con fallback por correo: %v", err)
			}
			idCalls := rec.idCallSnapshot()
			if len(idCalls) != 1 || idCalls[0].PermissionID != staleID {
				t.Fatalf("debe intentarse primero el ID guardado %q sin reintentos 4xx: %+v", staleID, idCalls)
			}
			emailCalls := rec.emailCallSnapshot()
			if len(emailCalls) != 1 || emailCalls[0].Email != "member-google@gmail.com" {
				t.Fatalf("debe caer a revocar por correo Google: %+v", emailCalls)
			}
			if d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
				t.Fatal("permiso nominal debe quedar revocado")
			}
			if d.HasPermission(*n.ExternalFileID, "member@app.test") {
				t.Fatal("nunca debe usarse el correo de registro Sigma")
			}
			if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com") != nil {
				t.Fatal("fila obsoleta debe eliminarse tras el fallback")
			}
			shares, _ := svc.shared.ListByNote(ctx, n.ID)
			if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncInSync {
				t.Fatalf("share debe quedar in_sync: %+v", shares)
			}
		})
	}
}

// TestRevokeEmailPermissionEdgeCases fija la semántica del helper: identidad
// vacía no toca Drive, 404 es idempotente (por ID o por correo), 400 sin correo
// de respaldo es error y un 404 en el fallback por correo también es idempotente.
func TestRevokeEmailPermissionEdgeCases(t *testing.T) {
	ctx := context.Background()

	t.Run("sin ID ni correo no llama Drive", func(t *testing.T) {
		svc, _, rec, _, _ := newRevokeTestService()
		if err := svc.revokeEmailPermission(ctx, "owner", "file-id", "", ""); err != nil {
			t.Fatalf("identidad vacía debe ser no-op: %v", err)
		}
		if err := svc.revokeEmailPermission(ctx, "owner", "file-id", "  ", "\t"); err != nil {
			t.Fatalf("identidad en blanco debe ser no-op: %v", err)
		}
		if len(rec.idCallSnapshot()) != 0 || len(rec.emailCallSnapshot()) != 0 {
			t.Fatalf("no debe llamar a Drive: id=%+v email=%+v", rec.idCallSnapshot(), rec.emailCallSnapshot())
		}
	})

	t.Run("ID 404 sin correo es idempotente", func(t *testing.T) {
		svc, _, rec, _, _ := newRevokeTestService()
		rec.setIDError("gone-id", &drive.DriveError{Code: 404, Message: "permission not found"})
		if err := svc.revokeEmailPermission(ctx, "owner", "file-id", "gone-id", ""); err != nil {
			t.Fatalf("404 por ID sin correo debe ser idempotente: %v", err)
		}
		if len(rec.idCallSnapshot()) != 1 || len(rec.emailCallSnapshot()) != 0 {
			t.Fatalf("solo debe intentar por ID: id=%+v email=%+v", rec.idCallSnapshot(), rec.emailCallSnapshot())
		}
	})

	t.Run("ID 400 sin correo devuelve error", func(t *testing.T) {
		svc, _, rec, _, _ := newRevokeTestService()
		rec.setIDError("bad-id", &drive.DriveError{Code: 400, Message: "invalid permission id"})
		if err := svc.revokeEmailPermission(ctx, "owner", "file-id", "bad-id", ""); err == nil {
			t.Fatal("400 sin correo de respaldo no puede inventar identidad ni converger")
		}
		if len(rec.idCallSnapshot()) != 1 || len(rec.emailCallSnapshot()) != 0 {
			t.Fatalf("solo debe intentar por ID: id=%+v email=%+v", rec.idCallSnapshot(), rec.emailCallSnapshot())
		}
	})

	t.Run("correo con 404 es idempotente", func(t *testing.T) {
		svc, _, rec, _, _ := newRevokeTestService()
		rec.setEmailError("gone@gmail.com", &drive.DriveError{Code: 404, Message: "file not found"})
		if err := svc.revokeEmailPermission(ctx, "owner", "file-id", "", "gone@gmail.com"); err != nil {
			t.Fatalf("404 por correo debe ser idempotente: %v", err)
		}
		if len(rec.emailCallSnapshot()) != 1 {
			t.Fatalf("debe intentar revocar por correo: %+v", rec.emailCallSnapshot())
		}
	})

	t.Run("fallback con 404 es idempotente", func(t *testing.T) {
		svc, _, rec, _, _ := newRevokeTestService()
		rec.setIDError("stale-id", &drive.DriveError{Code: 400, Message: "invalid permission id"})
		rec.setEmailError("gone@gmail.com", &drive.DriveError{Code: 404, Message: "file not found"})
		if err := svc.revokeEmailPermission(ctx, "owner", "file-id", "stale-id", "gone@gmail.com"); err != nil {
			t.Fatalf("fallback 404 debe ser idempotente: %v", err)
		}
		if len(rec.idCallSnapshot()) != 1 || len(rec.emailCallSnapshot()) != 1 {
			t.Fatalf("debe intentar ID y luego correo: id=%+v email=%+v", rec.idCallSnapshot(), rec.emailCallSnapshot())
		}
	})
}

// TestRevokeTransientFailurePersistsFailedAndConverges: un 5xx en la revocación
// deja la fila y el share en failed (reintentos acotados dentro del tick), y la
// reconciliación periódica reintenta con el permission ID hasta converger.
func TestRevokeTransientFailurePersistsFailedAndConverges(t *testing.T) {
	svc, d, rec, md, social := newRevokeTestService()
	ctx := context.Background()
	owner, member, group := uuid.NewString(), uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)
	social.AddMember(member, group)
	md.SetEmails(group, []string{"owner@app.test", "member@app.test"})

	dir := newOwnerExcludedDriveDirectory(group, owner, "owner-google@gmail.com", "member-google@gmail.com")
	svc.SetDriveEmailDirectory(dir)

	n := createPrivateNote(t, svc, owner)
	if _, err := svc.Share(ctx, owner, n.ID, group, "restricted"); err != nil {
		t.Fatalf("share restricted: %v", err)
	}
	row := managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com")
	if row == nil || row.DrivePermissionID == nil || *row.DrivePermissionID == "" {
		t.Fatalf("fila debe tener permission ID: %+v", row)
	}
	storedID := *row.DrivePermissionID
	rec.setIDError(storedID, &drive.DriveError{Code: 500, Message: "backend error"})

	dir.byGroup[group] = []string{"owner-google@gmail.com"}
	removeSocialMember(social, member, group)
	if err := svc.ReconcileGroupPermissions(ctx, group); err == nil {
		t.Fatal("el fallo transitorio de Drive debe propagarse")
	}
	failedRow := managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com")
	if failedRow == nil || failedRow.SyncStatus != model.PermissionSyncFailed {
		t.Fatalf("la fila debe persistir failed: %+v", failedRow)
	}
	shares, _ := svc.shared.ListByNote(ctx, n.ID)
	if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncFailed {
		t.Fatalf("el share debe quedar failed: %+v", shares)
	}
	idCalls := rec.idCallSnapshot()
	if len(idCalls) != driveRetryMaxAttempts {
		t.Fatalf("5xx transitorio debe reintentarse %d veces en el tick; got %d (%+v)", driveRetryMaxAttempts, len(idCalls), idCalls)
	}
	for _, call := range idCalls {
		if call.PermissionID != storedID {
			t.Fatalf("los reintentos deben usar el permission ID %q: %+v", storedID, call)
		}
	}
	if calls := rec.emailCallSnapshot(); len(calls) != 0 {
		t.Fatalf("un 5xx no debe caer a revocar por correo: %+v", calls)
	}
	if !d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("el permiso remoto sigue existiendo mientras la revocación falló")
	}

	rec.setIDError(storedID, nil)
	if err := svc.ReconcilePendingNotes(ctx); err != nil {
		t.Fatalf("reconciliación periódica: %v", err)
	}
	idCalls = rec.idCallSnapshot()
	if len(idCalls) != driveRetryMaxAttempts+1 || idCalls[len(idCalls)-1].PermissionID != storedID {
		t.Fatalf("la reconciliación debe reintentar una vez por ID y converger: %+v", idCalls)
	}
	if calls := rec.emailCallSnapshot(); len(calls) != 0 {
		t.Fatalf("la convergencia debe seguir usando ID, sin listar por correo: %+v", calls)
	}
	if d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("permiso remoto debe revocarse al converger")
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com") != nil {
		t.Fatal("fila debe eliminarse al converger")
	}
	shares, _ = svc.shared.ListByNote(ctx, n.ID)
	if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share debe converger a in_sync: %+v", shares)
	}
}

// TestRevoke403DoesNotFallBackToEmail: un 403 no invalida el permission ID; la
// fila queda failed y se reintenta por ID, sin intentar listar el ACL por
// correo (evita borrar el permiso equivocado o enmascarar un problema de auth).
func TestRevoke403DoesNotFallBackToEmail(t *testing.T) {
	svc, d, rec, md, social := newRevokeTestService()
	ctx := context.Background()
	owner, member, group := uuid.NewString(), uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)
	social.AddMember(member, group)
	md.SetEmails(group, []string{"owner@app.test", "member@app.test"})

	dir := newOwnerExcludedDriveDirectory(group, owner, "owner-google@gmail.com", "member-google@gmail.com")
	svc.SetDriveEmailDirectory(dir)

	n := createPrivateNote(t, svc, owner)
	if _, err := svc.Share(ctx, owner, n.ID, group, "restricted"); err != nil {
		t.Fatalf("share restricted: %v", err)
	}
	row := managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com")
	if row == nil || row.DrivePermissionID == nil || *row.DrivePermissionID == "" {
		t.Fatalf("fila debe tener permission ID: %+v", row)
	}
	storedID := *row.DrivePermissionID
	rec.setIDError(storedID, &drive.DriveError{Code: 403, Message: "permission denied"})

	dir.byGroup[group] = []string{"owner-google@gmail.com"}
	removeSocialMember(social, member, group)
	if err := svc.ReconcileGroupPermissions(ctx, group); err == nil {
		t.Fatal("403 debe propagarse como fallo")
	}
	if calls := rec.idCallSnapshot(); len(calls) != 1 || calls[0].PermissionID != storedID {
		t.Fatalf("403 no se reintenta ni cambia de ID en el tick: %+v", calls)
	}
	if calls := rec.emailCallSnapshot(); len(calls) != 0 {
		t.Fatalf("403 no debe habilitar fallback por correo: %+v", calls)
	}
	row = managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com")
	if row == nil || row.SyncStatus != model.PermissionSyncFailed {
		t.Fatalf("fila debe persistir failed: %+v", row)
	}
	if !d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("el permiso no debe tocarse ante 403")
	}

	rec.setIDError(storedID, nil)
	if err := svc.ReconcilePendingNotes(ctx); err != nil {
		t.Fatalf("reconcile recuperado: %v", err)
	}
	if calls := rec.idCallSnapshot(); len(calls) != 2 || calls[1].PermissionID != storedID {
		t.Fatalf("al recuperarse debe reintentar por ID: %+v", calls)
	}
	if calls := rec.emailCallSnapshot(); len(calls) != 0 {
		t.Fatalf("nunca debe caer a revocar por correo: %+v", calls)
	}
	if d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("permiso debe revocarse al recuperarse")
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com") != nil {
		t.Fatal("fila debe eliminarse al converger")
	}
}

// TestMemberWithoutDriveReadsViaSigmaThenLaterConnectGrantsAndLeaveRevokes:
// un miembro sin Google Drive conectado puede leer la nota restricted desde
// Sigma (la descarga usa el token del autor), no genera error de sync ni grant
// al correo de registro; al conectar Drive, la reconciliación periódica le
// concede reader automáticamente; al salir después, se revoca por su ID.
func TestMemberWithoutDriveReadsViaSigmaThenLaterConnectGrantsAndLeaveRevokes(t *testing.T) {
	svc, d, rec, md, social := newRevokeTestService()
	ctx := context.Background()
	owner, member, group := uuid.NewString(), uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)
	social.AddMember(member, group)
	md.SetEmails(group, []string{"owner@app.test", "member@app.test"})

	dir := newOwnerExcludedDriveDirectory(group, owner, "owner-google@gmail.com")
	dir.without[group] = 1
	svc.SetDriveEmailDirectory(dir)
	d.Disconnect(member)

	n := createPrivateNote(t, svc, owner)
	sh, err := svc.Share(ctx, owner, n.ID, group, "restricted")
	if err != nil {
		t.Fatalf("share restricted: %v", err)
	}
	if sh.PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("miembro sin Drive no debe generar error de sync: %+v", sh)
	}
	if len(d.GrantCalls) != 0 {
		t.Fatalf("no debe haber grants para el autor ni para un miembro sin Drive: %+v", d.GrantCalls)
	}
	if rows, _ := svc.shared.ListManagedPermissions(ctx, n.ID); len(rows) != 0 {
		t.Fatalf("sin miembros con Drive no debe haber filas gestionadas: %+v", rows)
	}
	for _, call := range d.GrantCalls {
		if call.Email == "member@app.test" || call.Email == "owner@app.test" {
			t.Fatalf("nunca debe concederse acceso al correo de registro Sigma: %+v", call)
		}
	}

	// Acceso Sigma mientras es miembro, sin conexión Drive propia.
	got, err := svc.Get(ctx, member, n.ID)
	if err != nil {
		t.Fatalf("miembro sin Drive debe poder leer la nota restricted en Sigma: %v", err)
	}
	if got.Content == nil || *got.Content == "" {
		t.Fatal("la nota debe servirse con contenido")
	}
	access, err := svc.GetAccess(ctx, member, n.ID)
	if err != nil {
		t.Fatalf("GetAccess miembro sin Drive: %v", err)
	}
	if !access.CanRead || access.AccessMode != "restricted" {
		t.Fatalf("acceso Sigma incorrecto: %+v", access)
	}
	if access.DriveSyncStatus != DriveSyncStatusSynced || access.DriveConnectionRequired {
		t.Fatalf("sin conexión Drive no debe reportarse error de sync ni conexión requerida: %+v", access)
	}

	// El miembro conecta Drive más tarde: la reconciliación periódica detecta
	// el correo Google conectado y concede reader automáticamente.
	dir.byGroup[group] = []string{"owner-google@gmail.com", "member-google@gmail.com"}
	dir.without[group] = 0
	dir.connected[member] = "member-google@gmail.com"
	d.Reconnect(member)

	if err := svc.ReconcilePendingNotes(ctx); err != nil {
		t.Fatalf("reconcile periódico tras conectar Drive: %v", err)
	}
	grants := append([]drive.GrantCall(nil), d.GrantCalls...)
	if len(grants) != 1 || grants[0].Email != "member-google@gmail.com" || grants[0].Role != "reader" {
		t.Fatalf("debe concederse reader al correo Google conectado: %+v", grants)
	}
	if !d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("el permiso Drive del miembro conectado debe existir")
	}
	if d.HasPermission(*n.ExternalFileID, "member@app.test") || d.HasPermission(*n.ExternalFileID, "owner-google@gmail.com") {
		t.Fatal("no debe existir permiso para el correo Sigma ni para el autor")
	}
	grantedRow := managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com")
	if grantedRow == nil || grantedRow.SyncStatus != model.PermissionSyncInSync || grantedRow.DrivePermissionID == nil || *grantedRow.DrivePermissionID != grants[0].PermissionID {
		t.Fatalf("fila debe persistir el permission ID otorgado: %+v (grant=%+v)", grantedRow, grants[0])
	}

	// Sale del grupo: se revoca por permission ID y pierde acceso Sigma.
	dir.byGroup[group] = []string{"owner-google@gmail.com"}
	dir.without[group] = 1
	delete(dir.connected, member)
	removeSocialMember(social, member, group)
	if err := svc.UnshareAll(ctx, member, group); err != nil {
		t.Fatalf("UnshareAll salida: %v", err)
	}
	idCalls := rec.idCallSnapshot()
	if len(idCalls) != 1 || idCalls[0].PermissionID != grants[0].PermissionID {
		t.Fatalf("la salida debe revocar por el permission ID otorgado %q: %+v", grants[0].PermissionID, idCalls)
	}
	if calls := rec.emailCallSnapshot(); len(calls) != 0 {
		t.Fatalf("no debe listar ACL por correo tras otorgar con ID: %+v", calls)
	}
	if d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("el permiso Drive debe revocarse al salir")
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com") != nil {
		t.Fatal("fila del miembro saliente debe eliminarse")
	}
	shares, _ := svc.shared.ListByNote(ctx, n.ID)
	if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share debe seguir in_sync tras la salida: %+v", shares)
	}
	if _, err := svc.Get(ctx, member, n.ID); err == nil {
		t.Fatal("quien salió del grupo ya no debe leer la nota restricted en Sigma")
	}
}

// TestLinkToRestrictedSwitchRemovesAnyonePermission: Link no otorga
// anyone/reader; si existía un ACL público legacy administrado por ID, el
// share Link lo revoca por ese ID (sin barrido por correo ni grant nuevo) y al
// pasar a Restricted solo queda el permiso nominal del miembro conectado.
func TestLinkToRestrictedSwitchRemovesAnyonePermission(t *testing.T) {
	svc, d, rec, md, social := newRevokeTestService()
	ctx := context.Background()
	owner, member, group := uuid.NewString(), uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)
	social.AddMember(member, group)
	md.SetEmails(group, []string{"owner@app.test", "member@app.test"})

	dir := newOwnerExcludedDriveDirectory(group, owner, "owner-google@gmail.com", "member-google@gmail.com")
	svc.SetDriveEmailDirectory(dir)

	n := createPrivateNote(t, svc, owner)
	legacyID, err := d.GrantLinkPermission(ctx, owner, *n.ExternalFileID)
	if err != nil {
		t.Fatalf("inyectar ACL legacy: %v", err)
	}
	if !d.HasAnyonePermission(*n.ExternalFileID) {
		t.Fatal("el ACL legacy inyectado debe existir")
	}
	if _, err := svc.shared.UpsertManagedPermission(ctx, &model.DriveManagedPermission{
		NoteID:            n.ID,
		ExternalFileID:    *n.ExternalFileID,
		PrincipalType:     model.PermissionPrincipalAnyone,
		PrincipalKey:      "",
		DrivePermissionID: &legacyID,
		Role:              "reader",
		SyncStatus:        model.PermissionSyncInSync,
	}); err != nil {
		t.Fatalf("persistir fila anyone legacy: %v", err)
	}
	legacyGrants := len(d.LinkGrantCalls)

	// Share legacy link creado directo en el store (el contrato de Share solo
	// acepta restricted); la convergencia lo sincroniza y barre el ACL legacy.
	linkShare, err := svc.shared.Create(ctx, n.ID, group, false, "link", 0)
	if err != nil {
		t.Fatalf("persistir share link legacy: %v", err)
	}
	if err := svc.reconcileNotePermissions(ctx, n.ID); err != nil {
		t.Fatalf("converger share link legacy: %v", err)
	}
	if shares, _ := svc.shared.ListByNote(ctx, n.ID); len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share link legacy debe quedar in_sync: %+v", shares)
	}
	if len(d.LinkGrantCalls) != legacyGrants {
		t.Fatalf("link no debe otorgar nuevo anyone/reader: %v", d.LinkGrantCalls)
	}
	idCalls := rec.idCallSnapshot()
	if len(idCalls) != 1 || idCalls[0].PermissionID != legacyID {
		t.Fatalf("debe revocarse el ACL legacy por su permission ID %q: %+v", legacyID, idCalls)
	}
	if calls := rec.emailCallSnapshot(); len(calls) != 0 {
		t.Fatalf("el barrido anyone nunca debe usar revocación por correo: %+v", calls)
	}
	if d.HasAnyonePermission(*n.ExternalFileID) {
		t.Fatal("Link no debe retener el permiso anyone/reader legacy")
	}
	if linkRow := managedRowByKey(t, svc, n.ID, model.PermissionPrincipalAnyone, ""); linkRow != nil {
		t.Fatalf("fila anyone obsoleta debe eliminarse: %+v", linkRow)
	}

	if err := svc.Unshare(ctx, owner, linkShare.ID); err != nil {
		t.Fatalf("unshare link: %v", err)
	}
	if got := len(rec.idCallSnapshot()); got != 1 {
		t.Fatalf("unshare link no debe repetir el barrido memorizado: %+v", rec.idCallSnapshot())
	}

	restrictedShare, err := svc.Share(ctx, owner, n.ID, group, "restricted")
	if err != nil {
		t.Fatalf("share restricted tras link: %v", err)
	}
	if restrictedShare.PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share restricted debe quedar in_sync: %+v", restrictedShare)
	}
	if len(d.LinkGrantCalls) != legacyGrants {
		t.Fatalf("restricted no debe volver a otorgar link: %+v", d.LinkGrantCalls)
	}
	if d.HasAnyonePermission(*n.ExternalFileID) {
		t.Fatal("restricted nunca debe conservar acceso público anyone")
	}
	if !d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("restricted debe conceder user/reader al miembro conectado")
	}
	if d.HasPermission(*n.ExternalFileID, "owner-google@gmail.com") || d.HasPermission(*n.ExternalFileID, "member@app.test") {
		t.Fatal("restricted solo debe conceder al correo Google del miembro, no al autor ni al registro Sigma")
	}
	grants := append([]drive.GrantCall(nil), d.GrantCalls...)
	if len(grants) != 1 || grants[0].Email != "member-google@gmail.com" || grants[0].Role != "reader" {
		t.Fatalf("restricted debe usar user/reader nominal: %+v", grants)
	}
	if calls := rec.emailCallSnapshot(); len(calls) != 0 {
		t.Fatalf("no debe haber revocaciones por correo en la transición: %+v", calls)
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalAnyone, "") != nil {
		t.Fatal("no debe quedar fila anyone en modalidad restricted")
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com") == nil {
		t.Fatal("debe existir fila nominal del miembro")
	}
}

// TestRestrictedToLinkSwitchRemovesIndividualsKeepsOwner: el cambio
// Restricted→Link (Unshare restricted + Share link) revoca los permisos
// individuales obsoletos por su ID, NO concede anyone/reader y solo barre por
// ID vacío cualquier ACL público residual; nunca revoca al autor del archivo.
func TestRestrictedToLinkSwitchRemovesIndividualsKeepsOwner(t *testing.T) {
	svc, d, rec, md, social := newRevokeTestService()
	ctx := context.Background()
	owner, member, group := uuid.NewString(), uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)
	social.AddMember(member, group)
	md.SetEmails(group, []string{"owner@app.test", "member@app.test"})

	dir := newOwnerExcludedDriveDirectory(group, owner, "owner-google@gmail.com", "member-google@gmail.com")
	svc.SetDriveEmailDirectory(dir)

	n := createPrivateNote(t, svc, owner)
	restrictedShare, err := svc.Share(ctx, owner, n.ID, group, "restricted")
	if err != nil {
		t.Fatalf("share restricted: %v", err)
	}
	if restrictedShare.PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share restricted in_sync: %+v", restrictedShare)
	}
	memberRow := managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com")
	if memberRow == nil || memberRow.DrivePermissionID == nil || *memberRow.DrivePermissionID == "" {
		t.Fatalf("fila nominal debe tener permission ID: %+v", memberRow)
	}
	memberPermissionID := *memberRow.DrivePermissionID
	if !d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("restricted debe crear el permiso nominal del miembro")
	}

	if err := svc.Unshare(ctx, owner, restrictedShare.ID); err != nil {
		t.Fatalf("unshare restricted: %v", err)
	}
	idCalls := rec.idCallSnapshot()
	if len(idCalls) != 1 || idCalls[0].PermissionID != memberPermissionID {
		t.Fatalf("debe revocarse el permiso individual por su ID %q: %+v", memberPermissionID, idCalls)
	}
	if d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("el permiso individual obsoleto debe eliminarse")
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com") != nil {
		t.Fatalf("fila individual obsoleta debe eliminarse")
	}

	// Share legacy link creado directo en el store; la convergencia lo
	// sincroniza y barre por ID vacío el ACL público residual.
	if _, err := svc.shared.Create(ctx, n.ID, group, false, "link", 0); err != nil {
		t.Fatalf("persistir share link legacy: %v", err)
	}
	if err := svc.reconcileNotePermissions(ctx, n.ID); err != nil {
		t.Fatalf("converger share link legacy: %v", err)
	}
	if shares, _ := svc.shared.ListByNote(ctx, n.ID); len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share link legacy debe quedar in_sync: %+v", shares)
	}
	if len(d.LinkGrantCalls) != 0 {
		t.Fatalf("link nunca debe conceder anyone/reader: %+v", d.LinkGrantCalls)
	}
	idCalls = rec.idCallSnapshot()
	if len(idCalls) != 2 || idCalls[0].PermissionID != memberPermissionID || idCalls[1].PermissionID != "" {
		t.Fatalf("tras revocar el permiso nominal solo cabe el barrido legacy por ID vacío: %+v", idCalls)
	}
	if calls := rec.emailCallSnapshot(); len(calls) != 0 {
		t.Fatalf("no debe haber revocaciones por correo: %+v", calls)
	}
	if d.HasAnyonePermission(*n.ExternalFileID) {
		t.Fatal("link no debe dejar anyone/reader en el archivo")
	}
	if d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("link no debe conservar permisos individuales obsoletos")
	}
	if d.HasPermission(*n.ExternalFileID, "owner-google@gmail.com") {
		t.Fatal("link no debe tocar ni agregar permiso al autor")
	}
	grants := append([]drive.GrantCall(nil), d.GrantCalls...)
	if len(grants) != 1 || grants[0].Email != "member-google@gmail.com" {
		t.Fatalf("no debe haber nuevos grants individuales al pasar a link: %+v", grants)
	}
	for _, call := range append(rec.idCallSnapshot(), rec.emailCallSnapshot()...) {
		if call.Email == "owner-google@gmail.com" || call.PermissionID == "owner-google@gmail.com" {
			t.Fatalf("nunca debe revocarse al autor: %+v", call)
		}
	}
	for _, call := range d.RevokeCalls {
		if call.Email == "owner-google@gmail.com" {
			t.Fatalf("nunca debe revocarse al autor: %+v", call)
		}
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com") != nil {
		t.Fatal("no debe quedar fila individual en modalidad link")
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalAnyone, "") != nil {
		t.Fatalf("link no debe persistir fila anyone")
	}
	if err := svc.ReconcilePendingNotes(ctx); err != nil {
		t.Fatalf("reconciliación posterior: %v", err)
	}
	if got := len(rec.idCallSnapshot()); got != 2 {
		t.Fatalf("el barrido legacy memorizado no debe repetirse: %+v", rec.idCallSnapshot())
	}
}

// TestRemoveMemberByKickBanReconcileStillRevokes: la revocación de Notes no
// depende del motivo de salida; si Social notifica expulsión/ban vía
// ReconcileGroupPermissions (o el hook se pierde y corre el reconciliador
// periódico), el permiso del miembro removido se revoca igualmente.
func TestRemoveMemberByKickBanReconcileStillRevokes(t *testing.T) {
	svc, d, rec, md, social := newRevokeTestService()
	ctx := context.Background()
	owner, member, group := uuid.NewString(), uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)
	social.AddMember(member, group)
	md.SetEmails(group, []string{"owner@app.test", "member@app.test"})

	dir := newOwnerExcludedDriveDirectory(group, owner, "owner-google@gmail.com", "member-google@gmail.com")
	svc.SetDriveEmailDirectory(dir)

	n := createPrivateNote(t, svc, owner)
	if _, err := svc.Share(ctx, owner, n.ID, group, "restricted"); err != nil {
		t.Fatalf("share restricted: %v", err)
	}
	memberRow := managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com")
	if memberRow == nil || memberRow.DrivePermissionID == nil {
		t.Fatalf("fila nominal: %+v", memberRow)
	}
	storedID := *memberRow.DrivePermissionID

	// Expulsión/ban: Social quitó la membresía y el hook no llegó a Notes.
	dir.byGroup[group] = []string{"owner-google@gmail.com"}
	removeSocialMember(social, member, group)
	if err := svc.ReconcilePendingNotes(ctx); err != nil {
		t.Fatalf("reconciliación periódica: %v", err)
	}
	idCalls := rec.idCallSnapshot()
	if len(idCalls) != 1 || idCalls[0].PermissionID != storedID {
		t.Fatalf("la red de seguridad debe revocar por ID al expulsado: %+v", idCalls)
	}
	if d.HasPermission(*n.ExternalFileID, "member-google@gmail.com") {
		t.Fatal("el permiso del expulsado debe revocarse")
	}
	if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalEmail, "member-google@gmail.com") != nil {
		t.Fatal("fila del expulsado debe eliminarse")
	}
	if err := svc.ReconcileGroupPermissions(ctx, group); err != nil {
		t.Fatal(err)
	}
	if len(rec.idCallSnapshot()) != 1 {
		t.Fatalf("reconciliación posterior idempotente no debe volver a revocar: %+v", rec.idCallSnapshot())
	}
}

// TestLegacyAnyoneSweepByReconcilerRetriesAndIsolatesRestricted: el
// reconciliador de notas Link barre un ACL anyone residual por ID vacío y
// memoriza el archivo; una nota solo Restricted no se barre.
func TestLegacyAnyoneSweepByReconcilerRetriesAndIsolatesRestricted(t *testing.T) {
	t.Run("reconciler Link limpia residual y memoriza", func(t *testing.T) {
		svc, d, rec, _, social := newRevokeTestService()
		ctx := context.Background()
		owner, group := uuid.NewString(), uuid.NewString()
		social.AddAdmin(owner, group)
		n := createPrivateNote(t, svc, owner)
		if _, err := svc.shared.Create(ctx, n.ID, group, false, "link", 0); err != nil {
			t.Fatal(err)
		}
		if err := svc.reconcileNotePermissions(ctx, n.ID); err != nil {
			t.Fatalf("converger share link legacy: %v", err)
		}
		if got := len(rec.idCallSnapshot()); got != 1 || rec.idCallSnapshot()[0].PermissionID != "" {
			t.Fatalf("share link legacy inicial debe barrer por ID vacío: %+v", rec.idCallSnapshot())
		}
		// Simula un proceso reiniciado (memo vacío) con ACL público residual
		// en el archivo (p. ej. creado por la estrategia anterior).
		svc.invalidateLinkAnyoneSweep(n.ID)
		if _, err := d.GrantLinkPermission(ctx, owner, *n.ExternalFileID); err != nil {
			t.Fatalf("inyectar ACL legacy: %v", err)
		}
		if !d.HasAnyonePermission(*n.ExternalFileID) {
			t.Fatal("ACL residual inyectado debe existir")
		}
		if err := svc.ReconcilePendingNotes(ctx); err != nil {
			t.Fatalf("reconcile Link: %v", err)
		}
		idCalls := rec.idCallSnapshot()
		if len(idCalls) != 2 || idCalls[1].PermissionID != "" || idCalls[1].FileID != *n.ExternalFileID {
			t.Fatalf("el reconciliador debe barrer el residual por ID vacío: %+v", idCalls)
		}
		if d.HasAnyonePermission(*n.ExternalFileID) {
			t.Fatal("el ACL legacy debe eliminarse")
		}
		if calls := rec.emailCallSnapshot(); len(calls) != 0 {
			t.Fatalf("el barrido anyone nunca revoca por correo: %+v", calls)
		}
		if !svc.isLinkAnyoneSweepClean(n.ID, *n.ExternalFileID) {
			t.Fatal("el barrido exitoso debe memorizarse por note_id+file_id")
		}
		if err := svc.ReconcilePendingNotes(ctx); err != nil {
			t.Fatal(err)
		}
		if got := len(rec.idCallSnapshot()); got != 2 {
			t.Fatalf("el reconciliador no debe repetir el barrido memorizado: %+v", rec.idCallSnapshot())
		}
	})

	t.Run("restricted-only no se barre", func(t *testing.T) {
		svc, d, rec, md, social := newRevokeTestService()
		ctx := context.Background()
		owner, member, group := uuid.NewString(), uuid.NewString(), uuid.NewString()
		social.AddAdmin(owner, group)
		social.AddMember(member, group)
		md.SetEmails(group, []string{"member-google@gmail.com"})
		n := createPrivateNote(t, svc, owner)
		if _, err := svc.Share(ctx, owner, n.ID, group, "restricted"); err != nil {
			t.Fatal(err)
		}
		if _, err := d.GrantLinkPermission(ctx, owner, *n.ExternalFileID); err != nil {
			t.Fatalf("inyectar ACL legacy: %v", err)
		}
		if err := svc.ReconcilePendingNotes(ctx); err != nil {
			t.Fatalf("reconcile: %v", err)
		}
		if calls := rec.idCallSnapshot(); len(calls) != 0 {
			t.Fatalf("una nota solo restricted no dispara barrido anyone: %+v", calls)
		}
		if calls := rec.emailCallSnapshot(); len(calls) != 0 {
			t.Fatalf("no debe haber revocaciones por correo: %+v", calls)
		}
		if !d.HasAnyonePermission(*n.ExternalFileID) {
			t.Fatal("restricted-only no está en el alcance del barrido Link periódico")
		}
	})
}

// TestLegacyAnyoneSweepFailurePersistsFailedAndRetries: un fallo 5xx/403 del
// barrido persiste una fila anyone 'failed' sin permission ID, deja el share
// failed y la reconciliación reintenta por ID vacío hasta converger.
func TestLegacyAnyoneSweepFailurePersistsFailedAndRetries(t *testing.T) {
	for _, tc := range []struct {
		name         string
		code         int
		wantAttempts int
	}{
		{"500_transitorio", 500, driveRetryMaxAttempts},
		{"403_definitivo", 403, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			svc, d, rec, _, social := newRevokeTestService()
			ctx := context.Background()
			owner, group := uuid.NewString(), uuid.NewString()
			social.AddAdmin(owner, group)
			n := createPrivateNote(t, svc, owner)
			if _, err := d.GrantLinkPermission(ctx, owner, *n.ExternalFileID); err != nil {
				t.Fatalf("inyectar ACL legacy: %v", err)
			}
			rec.setIDError("", &drive.DriveError{Code: tc.code, Message: "sweep failed"})

			if _, err := svc.shared.Create(ctx, n.ID, group, false, "link", 0); err != nil {
				t.Fatalf("persistir share link legacy: %v", err)
			}
			if err := svc.reconcileNotePermissions(ctx, n.ID); err == nil {
				t.Fatal("reconcile debe fallar mientras Drive falla")
			} else if !errors.Is(err, ErrDriveUnavailable) {
				t.Fatalf("reconcile err = %v; want ErrDriveUnavailable", err)
			}
			shares0, _ := svc.shared.ListByNote(ctx, n.ID)
			if len(shares0) != 1 || shares0[0].PermissionSyncStatus != model.PermissionSyncFailed {
				t.Fatalf("share debe quedar failed: %+v", shares0)
			}
			idCalls := rec.idCallSnapshot()
			if len(idCalls) != tc.wantAttempts {
				t.Fatalf("intentos de barrido = %d; want %d (%+v)", len(idCalls), tc.wantAttempts, idCalls)
			}
			for _, call := range idCalls {
				if call.PermissionID != "" {
					t.Fatalf("el barrido debe usar ID vacío: %+v", call)
				}
			}
			if calls := rec.emailCallSnapshot(); len(calls) != 0 {
				t.Fatalf("un fallo no debe caer a revocación por correo: %+v", calls)
			}
			failedRow := managedRowByKey(t, svc, n.ID, model.PermissionPrincipalAnyone, "")
			if failedRow == nil || failedRow.SyncStatus != model.PermissionSyncFailed {
				t.Fatalf("debe persistir fila anyone failed: %+v", failedRow)
			}
			if failedRow.DrivePermissionID != nil && *failedRow.DrivePermissionID != "" {
				t.Fatalf("la fila failed del barrido no debe inventar permission ID: %+v", failedRow)
			}
			if !d.HasAnyonePermission(*n.ExternalFileID) {
				t.Fatal("el ACL legacy debe permanecer mientras el barrido falló")
			}
			shares, _ := svc.shared.ListByNote(ctx, n.ID)
			if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncFailed {
				t.Fatalf("share persistido debe seguir failed: %+v", shares)
			}

			rec.setIDError("", nil)
			if err := svc.ReconcilePendingNotes(ctx); err != nil {
				t.Fatalf("reconciliación tras recuperar Drive: %v", err)
			}
			idCalls = rec.idCallSnapshot()
			if len(idCalls) != tc.wantAttempts+1 || idCalls[len(idCalls)-1].PermissionID != "" {
				t.Fatalf("el reconciliador debe reintentar una vez por ID vacío: %+v", idCalls)
			}
			if calls := rec.emailCallSnapshot(); len(calls) != 0 {
				t.Fatalf("el reintento no debe usar correo: %+v", calls)
			}
			if d.HasAnyonePermission(*n.ExternalFileID) {
				t.Fatal("el ACL legacy debe eliminarse al converger")
			}
			if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalAnyone, "") != nil {
				t.Fatal("la fila failed debe eliminarse al converger")
			}
			shares, _ = svc.shared.ListByNote(ctx, n.ID)
			if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncInSync {
				t.Fatalf("share debe converger a in_sync: %+v", shares)
			}
		})
	}
}

// TestLegacyAnyoneStoredIDInvalidFallsBackToEmptySweep: si el permission ID
// persistido de un anyone legacy es rechazado con 400/404, se cae al barrido
// por ID vacío (nunca a revocación por correo); un 403 no dispara fallback.
func TestLegacyAnyoneStoredIDInvalidFallsBackToEmptySweep(t *testing.T) {
	for _, code := range []int{400, 404} {
		t.Run(map[int]string{400: "400_invalid", 404: "404_missing"}[code], func(t *testing.T) {
			svc, d, rec, _, social := newRevokeTestService()
			ctx := context.Background()
			owner, group := uuid.NewString(), uuid.NewString()
			social.AddAdmin(owner, group)
			n := createPrivateNote(t, svc, owner)
			if _, err := d.GrantLinkPermission(ctx, owner, *n.ExternalFileID); err != nil {
				t.Fatalf("inyectar ACL legacy: %v", err)
			}
			const staleID = "stale-anyone-permission-id"
			if _, err := svc.shared.UpsertManagedPermission(ctx, &model.DriveManagedPermission{
				NoteID:            n.ID,
				ExternalFileID:    *n.ExternalFileID,
				PrincipalType:     model.PermissionPrincipalAnyone,
				PrincipalKey:      "",
				DrivePermissionID: stringPtr(staleID),
				Role:              "reader",
				SyncStatus:        model.PermissionSyncInSync,
			}); err != nil {
				t.Fatal(err)
			}
			rec.setIDError(staleID, &drive.DriveError{Code: code, Message: "permission id rejected"})

			if _, err := svc.shared.Create(ctx, n.ID, group, false, "link", 0); err != nil {
				t.Fatalf("persistir share link legacy: %v", err)
			}
			if err := svc.reconcileNotePermissions(ctx, n.ID); err != nil {
				t.Fatalf("reconcile share link legacy: %v", err)
			}
			shares, _ := svc.shared.ListByNote(ctx, n.ID)
			if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncInSync {
				t.Fatalf("share debe converger in_sync: %+v", shares)
			}
			idCalls := rec.idCallSnapshot()
			if len(idCalls) != 2 || idCalls[0].PermissionID != staleID || idCalls[1].PermissionID != "" {
				t.Fatalf("debe intentar el ID guardado y caer al barrido por ID vacío: %+v", idCalls)
			}
			if calls := rec.emailCallSnapshot(); len(calls) != 0 {
				t.Fatalf("el fallback anyone no revoca por correo: %+v", calls)
			}
			if d.HasAnyonePermission(*n.ExternalFileID) {
				t.Fatal("el barrido por ID vacío debe eliminar el anyone legacy")
			}
			if managedRowByKey(t, svc, n.ID, model.PermissionPrincipalAnyone, "") != nil {
				t.Fatal("la fila anyone obsoleta debe eliminarse")
			}
		})
	}

	t.Run("403_no_fallback", func(t *testing.T) {
		svc, d, rec, _, social := newRevokeTestService()
		ctx := context.Background()
		owner, group := uuid.NewString(), uuid.NewString()
		social.AddAdmin(owner, group)
		n := createPrivateNote(t, svc, owner)
		if _, err := d.GrantLinkPermission(ctx, owner, *n.ExternalFileID); err != nil {
			t.Fatalf("inyectar ACL legacy: %v", err)
		}
		const staleID = "forbidden-anyone-permission-id"
		if _, err := svc.shared.UpsertManagedPermission(ctx, &model.DriveManagedPermission{
			NoteID:            n.ID,
			ExternalFileID:    *n.ExternalFileID,
			PrincipalType:     model.PermissionPrincipalAnyone,
			PrincipalKey:      "",
			DrivePermissionID: stringPtr(staleID),
			Role:              "reader",
			SyncStatus:        model.PermissionSyncInSync,
		}); err != nil {
			t.Fatal(err)
		}
		rec.setIDError(staleID, &drive.DriveError{Code: 403, Message: "forbidden"})

		if _, err := svc.shared.Create(ctx, n.ID, group, false, "link", 0); err != nil {
			t.Fatalf("persistir share link legacy: %v", err)
		}
		if err := svc.reconcileNotePermissions(ctx, n.ID); err == nil {
			t.Fatal("reconcile debe fallar con 403 de Drive")
		} else if !errors.Is(err, ErrDriveUnavailable) {
			t.Fatalf("reconcile err = %v; want ErrDriveUnavailable", err)
		}
		shares, _ := svc.shared.ListByNote(ctx, n.ID)
		if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncFailed {
			t.Fatalf("share debe quedar failed: %+v", shares)
		}
		idCalls := rec.idCallSnapshot()
		if len(idCalls) != 1 || idCalls[0].PermissionID != staleID {
			t.Fatalf("un 403 no debe disparar barrido por ID vacío: %+v", idCalls)
		}
		if calls := rec.emailCallSnapshot(); len(calls) != 0 {
			t.Fatalf("un 403 no debe caer a correo: %+v", calls)
		}
		failedRow := managedRowByKey(t, svc, n.ID, model.PermissionPrincipalAnyone, "")
		if failedRow == nil || failedRow.SyncStatus != model.PermissionSyncFailed ||
			failedRow.DrivePermissionID == nil || *failedRow.DrivePermissionID != staleID {
			t.Fatalf("la fila failed debe conservar el ID guardado: %+v", failedRow)
		}
		if !d.HasAnyonePermission(*n.ExternalFileID) {
			t.Fatal("el ACL legacy debe permanecer mientras la revocación falló")
		}
	})
}

// TestLinkAnyoneSweepMemoInvalidation: la memoria del barrido se invalida al
// borrar la nota, al desaparecer la nota en el reconciliador y al cambiar el
// archivo remoto; cada archivo nuevo se barre una vez.
func TestLinkAnyoneSweepMemoInvalidation(t *testing.T) {
	t.Run("delete", func(t *testing.T) {
		svc, _, _, _, social := newRevokeTestService()
		ctx := context.Background()
		owner, group := uuid.NewString(), uuid.NewString()
		social.AddAdmin(owner, group)
		n := createPrivateNote(t, svc, owner)
		if _, err := svc.shared.Create(ctx, n.ID, group, false, "link", 0); err != nil {
			t.Fatal(err)
		}
		if err := svc.reconcileNotePermissions(ctx, n.ID); err != nil {
			t.Fatal(err)
		}
		fileID := *n.ExternalFileID
		if !svc.isLinkAnyoneSweepClean(n.ID, fileID) {
			t.Fatal("el share link debe memorizar el barrido")
		}
		if err := svc.Delete(ctx, owner, n.ID); err != nil {
			t.Fatalf("delete: %v", err)
		}
		if svc.isLinkAnyoneSweepClean(n.ID, fileID) {
			t.Fatal("Delete debe invalidar la memoria del barrido")
		}
	})

	t.Run("orphan missing note", func(t *testing.T) {
		svc, _, _, _, social := newRevokeTestService()
		ctx := context.Background()
		owner, group := uuid.NewString(), uuid.NewString()
		social.AddAdmin(owner, group)
		n := createPrivateNote(t, svc, owner)
		if _, err := svc.shared.Create(ctx, n.ID, group, false, "link", 0); err != nil {
			t.Fatal(err)
		}
		if err := svc.reconcileNotePermissions(ctx, n.ID); err != nil {
			t.Fatal(err)
		}
		fileID := *n.ExternalFileID
		if !svc.isLinkAnyoneSweepClean(n.ID, fileID) {
			t.Fatal("el share link debe memorizar el barrido")
		}
		if err := svc.notes.Delete(ctx, n.ID); err != nil {
			t.Fatalf("borrar nota directamente: %v", err)
		}
		if _, err := svc.shared.UpsertManagedPermission(ctx, &model.DriveManagedPermission{
			NoteID:         n.ID,
			ExternalFileID: fileID,
			PrincipalType:  model.PermissionPrincipalAnyone,
			PrincipalKey:   "",
			Role:           "reader",
			SyncStatus:     model.PermissionSyncFailed,
		}); err != nil {
			t.Fatal(err)
		}
		if err := svc.ReconcilePendingNotes(ctx); err != nil {
			t.Fatalf("reconcile con nota huérfana: %v", err)
		}
		if svc.isLinkAnyoneSweepClean(n.ID, fileID) {
			t.Fatal("el reconciliador debe invalidar la memoria al detectar nota inexistente")
		}
		if rows, _ := svc.shared.ListManagedPermissions(ctx, n.ID); len(rows) != 0 {
			t.Fatalf("filas huérfanas deben limpiarse: %+v", rows)
		}
	})

	t.Run("file change", func(t *testing.T) {
		svc, _, rec, _, social := newRevokeTestService()
		ctx := context.Background()
		owner, group := uuid.NewString(), uuid.NewString()
		social.AddAdmin(owner, group)
		n := createPrivateNote(t, svc, owner)
		oldFile := *n.ExternalFileID
		if _, err := svc.shared.Create(ctx, n.ID, group, false, "link", 0); err != nil {
			t.Fatal(err)
		}
		if err := svc.reconcileNotePermissions(ctx, n.ID); err != nil {
			t.Fatal(err)
		}
		if got := len(rec.idCallSnapshot()); got != 1 || rec.idCallSnapshot()[0].FileID != oldFile {
			t.Fatalf("primer barrido sobre archivo original: %+v", rec.idCallSnapshot())
		}
		const newFile = "new-drive-file-after-heal"
		if err := svc.notes.UpdateExternalFileID(ctx, n.ID, newFile); err != nil {
			t.Fatalf("cambiar external_file_id: %v", err)
		}
		if err := svc.ReconcilePendingNotes(ctx); err != nil {
			t.Fatalf("reconcile tras cambio de archivo: %v", err)
		}
		idCalls := rec.idCallSnapshot()
		if len(idCalls) != 2 || idCalls[1].PermissionID != "" || idCalls[1].FileID != newFile {
			t.Fatalf("el archivo nuevo debe barrerse una vez: %+v", idCalls)
		}
		if svc.isLinkAnyoneSweepClean(n.ID, oldFile) {
			t.Fatal("el archivo anterior no debe conservar la marca de limpio")
		}
		if !svc.isLinkAnyoneSweepClean(n.ID, newFile) {
			t.Fatal("el archivo nuevo debe quedar memorizado tras el barrido")
		}
		if err := svc.ReconcilePendingNotes(ctx); err != nil {
			t.Fatal(err)
		}
		if got := len(rec.idCallSnapshot()); got != 2 {
			t.Fatalf("no debe repetirse el barrido del archivo nuevo: %+v", rec.idCallSnapshot())
		}
	})
}
