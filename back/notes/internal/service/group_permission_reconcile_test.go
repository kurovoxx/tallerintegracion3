package service

import (
	"context"
	"errors"
	"testing"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

// fakeDriveEmailsWithOwner extiende fakeDriveEmails con la capacidad opcional
// ConnectedDriveEmailResolver para probar la exclusión del autor del ACL.
type fakeDriveEmailsWithOwner struct {
	*fakeDriveEmails
	connected    map[string]string
	connectedErr error
}

func (f *fakeDriveEmailsWithOwner) ConnectedDriveEmail(_ context.Context, userID string) (string, error) {
	if f.connectedErr != nil {
		return "", f.connectedErr
	}
	return f.connected[userID], nil
}

// TestReconcileGroupPermissionsJoinLeaveIdempotent: un alta concede el permiso
// Drive del nuevo miembro Google, una baja lo revoca, y repetir la
// reconciliación no vuelve a llamar a Drive (idempotencia).
func TestReconcileGroupPermissionsJoinLeaveIdempotent(t *testing.T) {
	svc, d, _, social := newRestrictedService()
	ctx := context.Background()
	owner, group := uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)
	social.AddMember(uuid.NewString(), group)

	fake := &fakeDriveEmails{byGroup: map[string][]string{
		group: {"owner@gmail.com", "member-a@gmail.com"},
	}}
	svc.SetDriveEmailDirectory(fake)

	n, err := svc.Create(ctx, owner, "nota", nil, "private", stringPtr("body"), "")
	if err != nil {
		t.Fatal(err)
	}
	sh, err := svc.Share(ctx, owner, n.ID, group, "restricted")
	if err != nil {
		t.Fatalf("share: %v", err)
	}
	if sh.PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share inicial in_sync: %+v", sh)
	}
	if len(d.GrantCalls) != 2 {
		t.Fatalf("esperaba 2 grants iniciales: %v", d.GrantCalls)
	}

	// Alta: nuevo integrante con Google Drive conectado.
	fake.byGroup[group] = []string{"owner@gmail.com", "member-a@gmail.com", "member-b@gmail.com"}
	if err := svc.ReconcileGroupPermissions(ctx, group); err != nil {
		t.Fatalf("reconcile alta: %v", err)
	}
	if len(d.GrantCalls) != 3 || d.GrantCalls[2].Email != "member-b@gmail.com" {
		t.Fatalf("solo debe concederse el nuevo miembro: %v", d.GrantCalls)
	}
	if len(d.RevokeCalls) != 0 {
		t.Fatalf("un alta no debe revocar: %v", d.RevokeCalls)
	}
	keys := permKeys(t, svc, n.ID)
	if _, ok := keys["member-b@gmail.com"]; !ok {
		t.Fatalf("falta la fila del nuevo miembro: %v", keys)
	}

	// Baja: member-a sale del grupo.
	fake.byGroup[group] = []string{"owner@gmail.com", "member-b@gmail.com"}
	if err := svc.ReconcileGroupPermissions(ctx, group); err != nil {
		t.Fatalf("reconcile baja: %v", err)
	}
	if len(d.GrantCalls) != 3 {
		t.Fatalf("una baja no debe re-otorgar permisos: %v", d.GrantCalls)
	}
	if len(d.RevokeCalls) != 1 || d.RevokeCalls[0].Email != "member-a@gmail.com" {
		t.Fatalf("debe revocarse solo el miembro que salió: %v", d.RevokeCalls)
	}
	keys = permKeys(t, svc, n.ID)
	if _, ok := keys["member-a@gmail.com"]; ok {
		t.Fatalf("fila obsoleta tras la baja: %v", keys)
	}
	if _, ok := keys["member-b@gmail.com"]; !ok {
		t.Fatalf("member-b debe conservar acceso: %v", keys)
	}

	// Idempotencia: repetir sin cambios no muta Drive.
	if err := svc.ReconcileGroupPermissions(ctx, group); err != nil {
		t.Fatalf("reconcile idempotente: %v", err)
	}
	if len(d.GrantCalls) != 3 || len(d.RevokeCalls) != 1 {
		t.Fatalf("reconciliación idempotente no debe llamar a Drive: grants=%v revokes=%v", d.GrantCalls, d.RevokeCalls)
	}
	shares, _ := svc.shared.ListByNote(ctx, n.ID)
	if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share debe seguir in_sync: %+v", shares)
	}
}

// TestReconcileGroupPermissionsDirectoryErrorMarksFailed: si el directorio
// falla, la reconciliación devuelve error y deja el share en failed; al
// recuperarse converge.
func TestReconcileGroupPermissionsDirectoryErrorMarksFailed(t *testing.T) {
	svc, d, _, social := newRestrictedService()
	ctx := context.Background()
	owner, group := uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)

	fake := &fakeDriveEmails{byGroup: map[string][]string{group: {"member@gmail.com"}}}
	svc.SetDriveEmailDirectory(fake)

	n, err := svc.Create(ctx, owner, "nota", nil, "private", stringPtr("body"), "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Share(ctx, owner, n.ID, group, "restricted"); err != nil {
		t.Fatalf("share: %v", err)
	}

	fake.err = errors.New("identity down")
	if err := svc.ReconcileGroupPermissions(ctx, group); err == nil {
		t.Fatal("debía propagar el fallo del directorio")
	}
	shares, _ := svc.shared.ListByNote(ctx, n.ID)
	if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncFailed {
		t.Fatalf("share debe quedar failed: %+v", shares)
	}

	fake.err = nil
	fake.byGroup[group] = []string{"member@gmail.com", "new@gmail.com"}
	if err := svc.ReconcileGroupPermissions(ctx, group); err != nil {
		t.Fatalf("reconcile recuperado: %v", err)
	}
	shares, _ = svc.shared.ListByNote(ctx, n.ID)
	if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share debe converger a in_sync: %+v", shares)
	}
	keys := permKeys(t, svc, n.ID)
	if _, ok := keys["new@gmail.com"]; !ok {
		t.Fatalf("nuevo miembro debe tener fila: %v", keys)
	}
	if len(d.GrantCalls) != 2 {
		t.Fatalf("debe concederse solo el nuevo miembro: %v", d.GrantCalls)
	}
}

// TestReconcileGroupPermissionsDriveErrorPropagates: un fallo de Drive se
// propaga, marca failed y se reintenta después.
func TestReconcileGroupPermissionsDriveErrorPropagates(t *testing.T) {
	svc, d, _, social := newRestrictedService()
	ctx := context.Background()
	owner, group := uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)

	fake := &fakeDriveEmails{byGroup: map[string][]string{group: {"member@gmail.com"}}}
	svc.SetDriveEmailDirectory(fake)

	n, err := svc.Create(ctx, owner, "nota", nil, "private", stringPtr("body"), "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Share(ctx, owner, n.ID, group, "restricted"); err != nil {
		t.Fatalf("share: %v", err)
	}

	fake.byGroup[group] = []string{"member@gmail.com", "new@gmail.com"}
	d.GrantErr = map[string]error{"new@gmail.com": errors.New("drive caido")}
	if err := svc.ReconcileGroupPermissions(ctx, group); err == nil {
		t.Fatal("debía propagar el fallo de Drive")
	}
	shares, _ := svc.shared.ListByNote(ctx, n.ID)
	if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncFailed {
		t.Fatalf("share debe quedar failed: %+v", shares)
	}
	keys := permKeys(t, svc, n.ID)
	if keys["new@gmail.com"] != model.PermissionSyncFailed {
		t.Fatalf("fila del nuevo miembro debe quedar failed: %v", keys)
	}

	d.GrantErr = nil
	if err := svc.ReconcileGroupPermissions(ctx, group); err != nil {
		t.Fatalf("reconcile recuperado: %v", err)
	}
	shares, _ = svc.shared.ListByNote(ctx, n.ID)
	if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("share debe converger: %+v", shares)
	}
	keys = permKeys(t, svc, n.ID)
	if keys["new@gmail.com"] != model.PermissionSyncInSync {
		t.Fatalf("fila debe quedar in_sync: %v", keys)
	}
}

// TestReconcilePendingNotesConvergesRestrictedSharesInSync: la convergencia
// periódica incluye notas con shares restricted aunque estén in_sync, cubriendo
// hooks Social→Notes perdidos o cambios de conexión Drive.
func TestReconcilePendingNotesConvergesRestrictedSharesInSync(t *testing.T) {
	svc, d, _, social := newRestrictedService()
	ctx := context.Background()
	owner, group := uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)

	fake := &fakeDriveEmails{byGroup: map[string][]string{group: {"member@gmail.com"}}}
	svc.SetDriveEmailDirectory(fake)

	n, err := svc.Create(ctx, owner, "nota", nil, "private", stringPtr("body"), "")
	if err != nil {
		t.Fatal(err)
	}
	sh, err := svc.Share(ctx, owner, n.ID, group, "restricted")
	if err != nil {
		t.Fatalf("share: %v", err)
	}
	if sh.PermissionSyncStatus != model.PermissionSyncInSync {
		t.Fatalf("estado inicial in_sync: %+v", sh)
	}
	// La nota no está en la cola de pendientes (todo in_sync).
	if ids, _ := svc.shared.ListNotesWithPendingPermissionSync(ctx, 100); len(ids) != 0 {
		t.Fatalf("no debería haber pendientes: %v", ids)
	}

	// Cambio de membresía sin hook: Social ya expone otro conjunto de correos.
	fake.byGroup[group] = []string{"member@gmail.com", "added@gmail.com"}
	if err := svc.ReconcilePendingNotes(ctx); err != nil {
		t.Fatalf("reconcile pending: %v", err)
	}
	keys := permKeys(t, svc, n.ID)
	if _, ok := keys["added@gmail.com"]; !ok {
		t.Fatalf("la convergencia periódica debe añadir el nuevo miembro: %v", keys)
	}
	if len(d.GrantCalls) != 2 || d.GrantCalls[1].Email != "added@gmail.com" {
		t.Fatalf("grant inesperado: %v", d.GrantCalls)
	}

	// También revoca bajas: ahora el miembro original sale.
	fake.byGroup[group] = []string{"added@gmail.com"}
	if err := svc.ReconcilePendingNotes(ctx); err != nil {
		t.Fatalf("reconcile pending baja: %v", err)
	}
	if !revokedEmail(revokeEmailsOf(d), "member@gmail.com") {
		t.Fatalf("la convergencia periódica debe revocar al saliente: %v", d.RevokeCalls)
	}
	keys = permKeys(t, svc, n.ID)
	if _, ok := keys["member@gmail.com"]; ok {
		t.Fatalf("fila obsoleta tras baja: %v", keys)
	}
	if _, ok := keys["added@gmail.com"]; !ok {
		t.Fatalf("added debe conservar acceso: %v", keys)
	}
}

// TestOwnerGoogleEmailExcludedFromManagedAcl: el autor es owner del archivo en
// Drive; si su correo Google figura entre los miembros del grupo no se le
// concede/revoca en Drive, y cualquier fila local obsoleta del owner se limpia
// sin llamar a Drive.
func TestOwnerGoogleEmailExcludedFromManagedAcl(t *testing.T) {
	svc, d, _, social := newRestrictedService()
	ctx := context.Background()
	owner, group := uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)

	fake := &fakeDriveEmailsWithOwner{
		fakeDriveEmails: &fakeDriveEmails{byGroup: map[string][]string{
			group: {"google-owner@gmail.com", "google-member@gmail.com"},
		}},
		connected: map[string]string{owner: "google-owner@gmail.com"},
	}
	svc.SetDriveEmailDirectory(fake)

	n, err := svc.Create(ctx, owner, "nota", nil, "private", stringPtr("body"), "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Share(ctx, owner, n.ID, group, "restricted"); err != nil {
		t.Fatalf("share: %v", err)
	}
	if len(d.GrantCalls) != 1 || d.GrantCalls[0].Email != "google-member@gmail.com" {
		t.Fatalf("no debe otorgarse permiso al correo del autor: %v", d.GrantCalls)
	}
	keys := permKeys(t, svc, n.ID)
	if _, ok := keys["google-owner@gmail.com"]; ok {
		t.Fatalf("no debe existir fila para el autor: %v", keys)
	}
	if _, ok := keys["google-member@gmail.com"]; !ok {
		t.Fatalf("el miembro debe conservar su fila: %v", keys)
	}

	// Fila local obsoleta del owner: se limpia sin revocación remota.
	if _, err := svc.shared.UpsertManagedPermission(ctx, &model.DriveManagedPermission{
		NoteID:         n.ID,
		ExternalFileID: *n.ExternalFileID,
		PrincipalType:  model.PermissionPrincipalEmail,
		PrincipalKey:   "google-owner@gmail.com",
		Role:           "reader",
		SyncStatus:     model.PermissionSyncInSync,
	}); err != nil {
		t.Fatal(err)
	}
	if err := svc.ReconcileGroupPermissions(ctx, group); err != nil {
		t.Fatalf("reconcile: %v", err)
	}
	if revokedEmail(revokeEmailsOf(d), "google-owner@gmail.com") {
		t.Fatalf("no debe revocarse remotamente al owner: %v", d.RevokeCalls)
	}
	keys = permKeys(t, svc, n.ID)
	if _, ok := keys["google-owner@gmail.com"]; ok {
		t.Fatalf("la fila local obsoleta del owner debe eliminarse: %v", keys)
	}
	if _, ok := keys["google-member@gmail.com"]; !ok {
		t.Fatalf("el miembro no debe verse afectado: %v", keys)
	}
}

// TestOwnerResolverErrorPropagates: un fallo al resolver el correo del owner
// no se ignora silenciosamente.
func TestOwnerResolverErrorPropagates(t *testing.T) {
	svc, _, _, social := newRestrictedService()
	ctx := context.Background()
	owner, group := uuid.NewString(), uuid.NewString()
	social.AddAdmin(owner, group)

	fake := &fakeDriveEmailsWithOwner{
		fakeDriveEmails: &fakeDriveEmails{byGroup: map[string][]string{group: {"member@gmail.com"}}},
		connected:       map[string]string{owner: "owner@gmail.com"},
		connectedErr:    errors.New("identity caido"),
	}
	svc.SetDriveEmailDirectory(fake)

	n, err := svc.Create(ctx, owner, "nota", nil, "private", stringPtr("body"), "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Share(ctx, owner, n.ID, group, "restricted"); err != nil {
		t.Fatalf("share: %v", err)
	}
	if err := svc.ReconcileGroupPermissions(ctx, group); err == nil {
		t.Fatal("debía propagar el error del resolver del owner")
	}
	shares, _ := svc.shared.ListByNote(ctx, n.ID)
	if len(shares) != 1 || shares[0].PermissionSyncStatus != model.PermissionSyncFailed {
		t.Fatalf("share debe quedar failed: %+v", shares)
	}
}

// TestReconcileGroupPermissionsInvalidGroup: id mal formado -> error de dominio.
func TestReconcileGroupPermissionsInvalidGroup(t *testing.T) {
	svc, _, _, _ := newRestrictedService()
	err := svc.ReconcileGroupPermissions(context.Background(), "no-es-uuid")
	var se *ServiceError
	if !errors.As(err, &se) || se.Code != utils.ErrBadRequest {
		t.Fatalf("esperaba %s, got %v", utils.ErrBadRequest, err)
	}
}
