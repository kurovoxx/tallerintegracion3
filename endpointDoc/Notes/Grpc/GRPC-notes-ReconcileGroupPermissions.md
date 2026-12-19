# gRPC notes.v1.NotesService/ReconcileGroupPermissions

RPC **interno** (servicio a servicio) que recalcula y converge los permisos de Google Drive de **todas** las notas compartidas con un grupo tras un cambio de membresía (alta, alta por código de invitación, salida, expulsión, ban o borrado de cuenta). Lo invoca Social de forma best-effort para que un integrante nuevo con Drive conectado reciba su permiso `reader` automáticamente y uno que sale lo pierda, sin re-compartir manualmente y aunque la nota sea de otro autor. Es idempotente y no tiene equivalente HTTP. Puerto `:9082`, solo red interna ([prefijos](../COMUN-notes.md#1-rutas-internas-y-prefijos-externos)).

## Req

- **RPC:** `notes.v1.NotesService/ReconcileGroupPermissions` (`back/proto/notes/v1/notes.proto:106`).
- **Mensaje de entrada** `ReconcileGroupPermissionsRequest` (`notes.proto:345-351`):

| Campo | Tipo | Obligatorio | Validación |
| --- | --- | --- | --- |
| `group_id` | string | sí | UUID. Vacío o inválido → `INVALID_ARGUMENT` (`ServiceError` `bad_request`, `back/notes/internal/service/note_service.go:3010-3013`; mapeo en `back/notes/internal/handler/grpc/errors.go`) |

- **Autenticación:** `NewAuthRouter` envía este método a `NewInternalAuth` (`back/notes/internal/interceptor/auth.go`). Exige metadata `x-internal-key` igual a `INTERNAL_API_KEY` (comparación de tiempo constante). Un JWT de usuario **no** sirve. No pasa por el gate de borrado de cuenta. Si `INTERNAL_API_KEY` está vacía en Notes, el interceptor responde `INTERNAL` "internal auth not configured".
- **Registro:** `back/notes/cmd/server/main.go` (mismo servidor gRPC que `UnshareAll`). Implementación `back/notes/internal/handler/grpc/server.go` (`ReconcileGroupPermissions`), que delega en `NoteService.ReconcileGroupPermissions`.

```sh
grpcurl -plaintext -import-path back/proto/notes -proto v1/notes.proto \
  -H "x-internal-key: $INTERNAL_API_KEY" \
  -d '{"groupId":"<uuid>"}' \
  localhost:9082 notes.v1.NotesService/ReconcileGroupPermissions
# {}
```

## Res

- **Éxito:** `ReconcileGroupPermissionsResponse{}` vacío. Todas las notas compartidas con el grupo quedaron convergidas o ya lo estaban.
- **Errores** (`mapError` → `InvalidArgument` / `Internal`; `errors.Join` conserva los errores tipados de cada nota):

| Código gRPC | Condición |
| --- | --- |
| `UNAUTHENTICATED` | Sin metadata, sin `x-internal-key` o clave incorrecta |
| `INTERNAL` "internal auth not configured" | `INTERNAL_API_KEY` vacía en Notes |
| `INVALID_ARGUMENT` | `group_id` vacío o no UUID |
| `INTERNAL` | Fallo de Postgres al paginar `ListByGroup`, o fallo al recalcular/aplicar permisos en una o más notas (directorio de miembros/correos caído, error de Drive, fallo del resolver del correo Drive del autor). El/los errores se acumulan con `errors.Join` y se devuelven juntos; las notas que fallaron quedan en `failed` para reintento |

- **Idempotencia:** recalcular una nota ya convergida no llama a Drive (solo `toGrant`/`stale` con cambios reales generan altas/revocaciones); repetir el RPC sin cambios de membresía no muta Drive ni filas administradas.
- **No revierte la membresía:** el RPC solo converge permisos; la membresía en Social ya fue modificada antes de invocarlo. El acceso en la app (Notes `hasReadAccess`/`GetAccess` consultan Social `IsMember` para `restricted`) cambia de inmediato de forma independiente de Drive.

**Efectos** (`NoteService.ReconcileGroupPermissions`, `back/notes/internal/service/note_service.go:3010-3040`), síncronos dentro del RPC:

1. Valida que `group_id` sea UUID.
2. Pagina `SharedStore.ListByGroup(ctx, groupID, 100, cursor)` hasta agotar páginas, deduplicando `NoteID` (una nota con varios vínculos al grupo se procesa una vez).
3. Por cada nota llama `reconcileNotePermissions` (`note_service.go:3054-3076`):
   - adquiere el lock distribuido por nota (`WithNoteLock`);
   - lee la nota y todos sus shares (`ListByNote`);
   - relanza `ComputeDesiredDrivePermissions` con la visibilidad y **todos** los shares de la nota (grupos `restricted` → miembros actuales del grupo vía Social `GetMembers` + correos de `identity.oauth_connections` con `provider='google_drive'` y `revoked_at IS NULL`; `anyone` solo si `visibility=public`; un share `link` nunca genera `anyone`). Si el cálculo falla, marca `permission_sync_status=failed` de la nota y devuelve el error;
   - ejecuta `syncDrivePermissions` con el token del autor: persiste el estado deseado (`pending`), revoca bajas obsoletas (`anyone` por su permission ID almacenado o barrido de ID vacío si falta o Drive responde 400/404, nunca por correo; usuarios primero por su `drive_permission_id` persistido con `RevokePermissionByID` y fallback al correo Google guardado en `PrincipalKey` solo si el ID falta o Drive lo rechaza como inválido/inexistente 400/404; nunca por correo de registro Sigma; 404/not-found es idempotente; sin identidad no se llama a Drive; 403/5xx no hace fallback y queda `failed` para reintento), barre `anyone` residual si la nota tiene algún share `link` (`sweepLegacyAnyone`), otorga altas (`reader`, `sendNotificationEmail=false`; 409 cuenta como ya otorgado) y actualiza filas `in_sync`/`failed` y `permission_sync_status` de los shares solo después de aplicar cada cambio. Si el barrido falla, persiste una fila `anyone` con `drive_permission_id` nulo en `failed` y devuelve `ErrDriveUnavailable`. El cliente real omite `pageToken` cuando está vacío (evita el 403 `pageTokenExpired` en el listado por ID vacío); los fallos transitorios se reintentan hasta 3 veces por tick;
   - el correo de Google Drive del **autor** se excluye del ACL administrado (el autor es owner del archivo y no se le concede ni revoca permiso); una fila local obsoleta con su correo se elimina sin llamada a Drive. Si resolver su correo falla, la nota queda `failed` y se propaga el error.
4. Si una nota falla, continúa con las demás y devuelve el error combinado. El fallo queda visible en `permission_sync_status=failed` (listado del grupo y `GET /notes/:id/access`) y será reintentado por el reconciliador.

**Segundo plano (red de seguridad):** además del hook de Social, `ReconcilePendingNotes` (ticker cada 30 s, `NOTES_RECONCILE_INTERVAL`) ejecuta `reconcileRestrictedShareNotes` (recorre hasta 20 notas con shares `restricted` por cursor keyset `note_id`, `restrictedReconcileCursor`, y aplica `reconcileNotePermissions`; al agotar página el cursor vuelve a `""`) y `reconcileLinkShareNotes` (hasta 20 notas con shares `link` por cursor keyset `note_id`, `linkReconcileCursor`, sobre `ListNotesWithLinkShares`, que ejecuta el barrido de `anyone` residual con memoización `linkAnyoneSweepClean` invalidada ante cambio de archivo, fallo, borrado o cambio de estado deseado). Cubre hooks perdidos, fallos transitorios, cambios de conexión/desconexión de Drive de integrantes y ACL públicos residuales de la política anterior de Link. Ver [COMUN §5](../COMUN-notes.md#5-ciclo-de-vida-de-los-permisos-de-drive).

**Miembros sin Drive y conexión posterior:** los miembros sin `google_drive` conectado se omiten del ACL Drive (no se usa su correo de registro Sigma) y no generan error de sincronización; su lectura en Sigma sigue funcionando con el token del autor mientras pertenezcan al grupo. No hay hook OAuth en Auth: al conectar Drive más tarde, el reconciliador periódico lee `identity.oauth_connections` en vivo y en el siguiente tick que procese la nota le concede `reader` con su correo Google conectado (el lote de 20 por tick puede retrasar notas si hay muchas `restricted`). Si luego sale/expulsado, se revoca normalmente por su permission ID.

## Invocación (Front / Otros Servicios)

- **Frontend Flutter:** No la llama (el front no usa gRPC).
- **Social → Notes** (best-effort, en goroutine):
  - Interfaz `NotesGroupReconciler { ReconcileGroupPermissions(ctx, groupID) error }` (`back/social/internal/service/notes_grpc.go`), implementada por `notesGRPCUnsharer` (mismo cliente que `UnshareAll`) enviando `x-internal-key`, timeout 5 s (`notesReconcileTimeout`). `NewGroupService` inyecta el mismo cliente en `unsharer` y `reconciler`; `SetNotesReconciler` permite sustituirlo/desactivarlo en tests.
  - `GroupService.reconcileGroupPermissions(groupID)` (`back/social/internal/service/group_service.go:238-250`) lanza `GoBestEffort("notes-reconcile-group", ...)`; si falla, solo registra el error en el log. No hay fallback HTTP: la convergencia periódica de Notes cubre fallos transitorios.
  - Disparadores (siempre, independientemente de `cleanup_shared_notes`): `JoinGroup`, `JoinByInviteCode`, `LeaveGroup`, `KickMember`, `BanMember` y `HandleAccountDeletion` por cada grupo afectado (también sin JWT disponible en el borrado de cuenta).
  - `cleanup_shared_notes=true` sigue usando `UnshareAll` para retirar los vínculos propios del usuario; la convergencia de permisos de las notas restantes ocurre igualmente vía `ReconcileGroupPermissions`.

## Flujo

1. Social modifica la membresía y llama en background a `notesGRPCUnsharer.ReconcileGroupPermissions(ctx, groupID)` con `x-internal-key`.
2. `NewLogging` → `NewAuthRouter` → `NewInternalAuth` (valida clave interna).
3. `NotesServer.ReconcileGroupPermissions` → `NoteService.ReconcileGroupPermissions`.
4. `ListByGroup` paginado → deduplicación por `NoteID` → por nota `WithNoteLock` → `ListByNote` → `ComputeDesiredDrivePermissions` (Social `GetMembers` + `identity.oauth_connections`) → `syncDrivePermissions` (Drive síncrono, token del autor) → estado de shares/filas.
5. Respuesta vacía en éxito o error combinado (`errors.Join`) que Social registra sin romper la operación de membresía. La UI refleja el fallo con el badge de permisos Drive pendiente/fallido del listado del grupo.

## Tests

| Archivo:línea | Prueba | Qué comprueba | Tipo |
| --- | --- | --- | --- |
| `back/notes/internal/handler/grpc/server_test.go:221,229,237,245` | `TestReconcileGroupPermissionsWithoutInternalKeyIsUnauthenticated`, `...WithUserJWTIsUnauthenticated`, `...WithInvalidInternalKeyIsUnauthenticated`, `TestReconcileGroupPermissionsRejectsInvalidGroup` | Auth `x-internal-key`, rechazo de JWT de usuario y `INVALID_ARGUMENT` para grupo inválido | Unitaria gRPC (bufconn, stores memoria, Drive mock) |
| `server_test.go:264` | `TestReconcileGroupPermissionsWithInternalKeyConverges` | Alta concede permiso al nuevo miembro y baja lo revoca, vía RPC interno | Unitaria gRPC |
| `back/notes/internal/service/group_permission_reconcile_test.go` | `TestReconcileGroupPermissionsJoinLeaveIdempotent`, `TestReconcileGroupPermissionsDirectoryErrorMarksFailed`, `TestReconcileGroupPermissionsDriveErrorPropagates`, `TestReconcilePendingNotesConvergesRestrictedSharesInSync`, `TestOwnerGoogleEmailExcludedFromManagedAcl`, `TestOwnerResolverErrorPropagates`, `TestReconcileGroupPermissionsInvalidGroup` | Alta/baja, idempotencia, fallos visibles/reintento, convergencia periódica, exclusión del owner y error de dominio | Unitaria (Drive fake/mock) |
| `back/notes/internal/service/drive_emails_test.go:285` | `TestDriveEmailDirectoryConnectedDriveEmailDelegatesWhenSupported` | Capacidad opcional `ConnectedDriveEmail` del directorio | Unitaria (stores falsos) |
| `back/social/internal/service/group_service_test.go:1231,1264,1282,1298` | `TestNotesGRPCReconcileGroupPermissionsSendsInternalKey`, `TestJoinNotifiesNotesReconciler`, `TestReconcileFailureDoesNotBreakMembershipChange`, `TestAccountDeletionNotifiesNotesReconcilerWithoutToken` | Cliente Social envía clave interna, hooks en alta/borrado de cuenta y fallo best-effort no rompe la membresía | Unitaria (bufconn) |
| `back/notes/internal/service/drive_permission_revocation_test.go:180` | `TestRevokePrefersStoredPermissionIDAndProtectsOwnerAndPeers` | Baja revoca por permission ID persistido sin tocar owner ni miembros vigentes | Unitaria (Drive fake envuelto) |
| `drive_permission_revocation_test.go:253,296,350,415,492` | `TestRevokeBlankIDFallsBackToStoredGoogleEmail`, `TestRevokeInvalidIDFallsBackToGoogleEmail`, `TestRevokeEmailPermissionEdgeCases`, `TestRevokeTransientFailurePersistsFailedAndConverges`, `TestRevoke403DoesNotFallBackToEmail` | Fallback por correo Google solo con ID ausente/inválido, 404 idempotente, 5xx/403 `failed` y reintento por ID | Unitaria (Drive fake) |
| `drive_permission_revocation_test.go:556` | `TestMemberWithoutDriveReadsViaSigmaThenLaterConnectGrantsAndLeaveRevokes` | Miembro sin Drive lee en Sigma sin error de sync; al conectar recibe `reader` en tick periódico; al salir se revoca por ID | Unitaria (Drive fake) |
| `drive_permission_revocation_test.go:667,768,868` | `TestLinkToRestrictedSwitchRemovesAnyonePermission`, `TestRestrictedToLinkSwitchRemovesIndividualsKeepsOwner`, `TestRemoveMemberByKickBanReconcileStillRevokes` | Cambio de modalidad barre `anyone` residual o limpia ACL individual sin tocar owner y sin volver a otorgar `anyone`; reconciliación tras kick/ban revoca por ID | Unitaria (Drive fake) |
| `drive_permission_revocation_test.go:916,994,1076,1175` | `TestLegacyAnyoneSweepByReconcilerRetriesAndIsolatesRestricted`, `TestLegacyAnyoneSweepFailurePersistsFailedAndRetries`, `TestLegacyAnyoneStoredIDInvalidFallsBackToEmptySweep`, `TestLinkAnyoneSweepMemoInvalidation` | `reconcileLinkShareNotes`: barre `anyone` residual en notas Link aislándolo de Restricted, persiste fila fallida y reintenta, usa ID almacenado o barrido de ID vacío si Drive da 400/404, y memoiza/invalida el barrido por nota→archivo | Unitaria (Drive fake) |
| `back/notes/internal/drive/permission_revoke_test.go:26,70,111,138,157,197` | `TestRealRevokePermissionByIDEmptyIDOmitsEmptyPageTokenAndPaginates`, `TestRealRevokePermissionPaginatesSkipsOwnerAndCaseInsensitiveEmail`, `TestRealRevokePermissionNotFoundAndBlankEmailAreIdempotent`, `TestRealRevokePermissionByIDInvalid400IsTypedForFallback`, `TestRealGrantPermissionPolicy`, `TestMockRevokePermissionByIDLogsNominalAsEmailRevoke` | Cliente HTTP falso: `.PageToken` omitido si vacío (fix 403 `pageTokenExpired`), paginación, 404 idempotente, correo vacío, error 400 tipado, política ACL `user/reader` y `anyone/reader` | Unitaria (transporte HTTP falso) |

Las pruebas de Drive usan dobles/fakes o transporte HTTP falso; no validan OAuth ni ACL contra Google Drive real. Validación manual pendiente en [COMUN §8](../COMUN-notes.md#8-validación-manual-pendiente-en-google-drive-real).
