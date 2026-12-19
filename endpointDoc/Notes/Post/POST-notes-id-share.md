# POST /notes/{id}/share

Comparte una nota propia con un grupo de Social en modo `link` o `restricted`. Primero guarda la intención en Postgres (`notes.shared_notes` + estado deseado en `notes.drive_managed_permissions`) y luego aplica los permisos en Drive. Ruta interna del backend Notes (`:8082`). Desde el navegador: `POST https://ti3-brojas.dev.censei.cl/api-notes/notes/<id>/share` ([prefijos](../COMUN-notes.md#1-rutas-internas-y-prefijos-externos)). Equivalente gRPC: `NotesService/ShareNote`.

## Req

- **Registro:** `back/notes/cmd/server/main.go:207` → `protected.POST("/notes/:id/share", h.Share)`. Handler `back/notes/internal/handler/http/note_handler.go:717-744` (`Share`).
- **Autenticación:** `RequireAuth` (`main.go:192`). Ver [COMUN §2](../COMUN-notes.md#2-autenticación-http).
- **Permiso:** autor de la nota **y** miembro del grupo según Social (`back/notes/internal/service/note_service.go`, `shareLocked`); además el autor debe ser admin del grupo o miembro con `can_share_notes` (Social `IsAdmin` / `CanShareNotes`, si no `403`).
- **Path:** `id` UUID de la nota (no UUID → 404 `not_found`).
- **Body JSON** (`shareRequest`, `note_handler.go:712-715`), límite 1 MiB:

| Campo | Tipo | Obligatorio | Validación |
| --- | --- | --- | --- |
| `group_id` | string | sí | Binding `required,uuid`. No se comprueba que el grupo exista más allá de la membresía |
| `access_mode` | string | sí | Binding `oneof=link restricted` |

```json
{"group_id":"55555555-5555-4555-8555-555555555555","access_mode":"restricted"}
```

- `link`: cualquier usuario autenticado de Sigma que conozca el enlace o el UUID puede leer la nota mediante `GET /notes/:id` (JWT obligatorio, sin acceso anónimo; solo el autor edita). La lectura es mediada por el backend con el token Drive del autor y **en Drive no se otorga ningún permiso por Link**: nunca `anyone`/`reader` ni `GrantLinkPermission`. Si la nota es `public`, conserva su `anyone/reader`; si existía un `anyone` residual de la política anterior de Link, se barre (por su permission ID o barrido de ID vacío, nunca por correo).
- `restricted`: solo miembros actuales del grupo leen en Sigma; en Drive se otorga `reader` por correo a cada miembro con Drive conectado. Un miembro sin Drive puede leer en Sigma mientras sea miembro (la descarga usa el token del autor), no genera error de sincronización y no recibe permiso con su correo Sigma; si conecta Drive después, el reconciliador periódico le concede `reader` en el siguiente tick que procese la nota (~30 s, lote de 20 por cursor keyset; sin hook OAuth en Auth). El correo Drive del autor se excluye del ACL administrado porque ya es owner.

## Res

**201 Created** (`note_handler.go:743`)

```json
{"shared_note_id":"66666666-6666-4666-8666-666666666666"}
```

Para `access_mode=link` y con `PUBLIC_NOTES_APP_URL` configurado como origen válido, la respuesta incluye además `link_url`:

```json
{
  "shared_note_id": "66666666-6666-4666-8666-666666666666",
  "link_url": "https://ti3-brojas.dev.censei.cl/notes/11111111-1111-4111-8111-111111111111"
}
```

- `shared_note_id`: UUID de la fila en `notes.shared_notes`. Es el identificador que exige [DELETE /notes/shared/{id}](../Delete/DELETE-notes-shared-sharedNoteId.md).
- `link_url` (opcional, solo `access_mode=link`): URL autenticada `<PUBLIC_NOTES_APP_URL>/notes/<uuid>`; se omite en `restricted`, si `PUBLIC_NOTES_APP_URL` está vacío o es inválido, o si el UUID no es canónico. El equivalente gRPC `ShareNote` no incluye `link_url` (campo HTTP-only). `PUBLIC_NOTES_APP_URL` acepta solo origen `http`/`https` sin path, query, fragmento ni credenciales ([COMUN §1](../COMUN-notes.md#1-rutas-internas-y-prefijos-externos)).
- Se responde **201 aunque Drive falle**: el share queda guardado con `permission_sync_status=failed` (`shareLocked`). El HTTP no informa ese estado; puede consultarse con `GET /notes/:id/access` (`drive_sync_status`).
- Compartir dos veces la misma nota con el mismo grupo se rechaza con **409 `already_shared`** (ver errores y sección [Duplicados](#duplicados-409-en-vez-de-no-op)); no se crea una segunda fila ni se tocan permisos de Drive.

**Errores**

| HTTP | `error.code` | Condición |
| --- | --- | --- |
| 400 | `bad_request` "group_id y access_mode requeridos" | Body inválido o fuera del binding (`note_handler.go:730-737`) |
| 403 | `forbidden` "Acceso denegado" | No es el autor (`shareLocked`), no es miembro del grupo, o no es admin ni miembro con `can_share_notes` |
| 404 | `not_found` "nota no encontrada" | `id` no UUID o nota inexistente (`L1983-1985`) |
| 409 | `already_shared` "Este apunte ya está compartido en este grupo" | Ya existe un vínculo `(note_id, group_id)`, con cualquier `access_mode`. Se comprueba bajo el lock por nota (`shareLocked`) y lo respalda `UNIQUE (note_id, group_id)` (migración `005_shared_notes_unique_group.sql`; una carrera que choque con el índice también responde 409). Para cambiar el modo: `DELETE /notes/shared/{sharedNoteId}` y volver a compartir |
| 413 | `file_too_large` | Body > 1 MiB |
| 500 | `internal_error` | Social no responde al comprobar membresía/admin (`shareLocked`), no se pudo calcular el estado deseado (directorio de miembros o correos caído; `restricted` falla cerrado), o fallo de Postgres |
| 401 / 423 / 503 | ver [COMUN §2](../COMUN-notes.md#2-autenticación-http) | Middleware |

**Efectos antes de responder** (bajo `pg_advisory_xact_lock` por nota, `WithNoteLock`, `back/notes/internal/repository/shared_repository.go:43`):

1. Consulta a Social (gRPC `social:9083`, `x-internal-key`): `IsMember`, `IsAdmin` (para `is_admin_note` y autorización de compartición) y `CanShareNotes` cuando no es admin; `GetFollowersCount` devuelve siempre 0 en el adaptador gRPC (`back/notes/internal/service/social_grpc_adapter.go`).
2. Calcula el estado deseado = visibilidad + todos los shares (incluido el nuevo) (`ComputeDesiredDrivePermissions`, `note_service.go:2572`): `anyone` solo si `visibility == "public"`; para cada grupo `restricted`:
   - user_id de los miembros con Social `GetMembers` (`social_grpc_adapter.go`);
   - correo de la **cuenta Google Drive conectada** de cada uno, leído directamente de `identity.oauth_connections.external_account_email` (`provider='google_drive'`, `revoked_at IS NULL`) (`back/notes/internal/service/drive_email_directory.go:50-78,110-117`; cableado en `main.go`);
   - miembros sin Drive se omiten y se registra un aviso; no se usa su correo de registro (`restrictedGroupEmails`);
   - correos en minúsculas, válidos y sin duplicados (`back/notes/internal/service/member_directory.go:31-46`);
   - el correo de Google Drive del **autor** se excluye del ACL administrado: el autor ya es owner del archivo y no se le concede ni revoca permiso en Drive. Si existía una fila local obsoleta con su correo, se elimina sin llamar a Drive. La exclusión usa la capacidad opcional `ConnectedDriveEmailResolver.ConnectedDriveEmail(ctx, userID)` (`back/notes/internal/service/drive_email_directory.go`), implementada por `driveEmailDirectory` y `PGDriveEmailStore`; los dobles de prueba sin esa capacidad mantienen el comportamiento previo. Si resolver el correo del autor falla, el share queda `failed` y el error se propaga.
3. INSERT en `notes.shared_notes` (`access_mode`, `is_admin_note`, `author_followers_snapshot`) (`shareLocked`; `shared_repository.go`).
4. `syncDrivePermissions` (`note_service.go:2663`) con el token del autor:
   - persiste cada permiso deseado como `pending` en `notes.drive_managed_permissions`;
   - `restricted`: `Permissions.Create` `type=user`, `role=reader`, `sendNotificationEmail=false` por correo, guardando el ID de permiso devuelto (`back/notes/internal/drive/real_client.go:416-437`). Un 409 de Drive (ya existe) cuenta como éxito;
   - `link`: **no otorga ningún permiso público** (`anyone` queda solo para `visibility=public`); ejecuta el barrido de `anyone` residual de la política anterior (`sweepLegacyAnyone`, por ID almacenado o barrido de ID vacío si falta o Drive responde 400/404; nunca por correo; 404 idempotente). Si el barrido falla, persiste una fila `anyone` con `drive_permission_id` nulo en `failed` y devuelve `ErrDriveUnavailable` para reintento;
   - `public` sin `anyone` vigente: `GrantLinkPermission` `type=anyone`, `role=reader`, `allowFileDiscovery=false` (`real_client.go:439-455`), sin cambios respecto de notas públicas;
   - marca cada fila `in_sync` o `failed` solo después de aplicar el cambio y actualiza `permission_sync_status` de los shares de la nota. Los fallos tempranos (resolver el correo Drive del autor o `ListManagedPermissions`) también marcan los shares como `failed` para que el fallo quede visible y reintentable.

Ciclo completo de permisos: [COMUN §5](../COMUN-notes.md#5-ciclo-de-vida-de-los-permisos-de-drive).

**Segundo plano y cambios de membresía:** si algún permiso quedó `failed`, el reconciliador (cada 30 s) vuelve a calcular y aplicar el estado deseado (`reconcileManagedPermissions`). Además, cualquier cambio de membresía en Social (alta normal o por código de invitación, salida, expulsión, ban y borrado de cuenta) dispara best-effort el RPC interno `NotesService/ReconcileGroupPermissions(group_id)` con `x-internal-key` ([doc](../Grpc/GRPC-notes-ReconcileGroupPermissions.md)), que recalcula el ACL de todas las notas compartidas con el grupo: un nuevo integrante con Drive conectado recibe permiso automáticamente y uno que sale lo pierde aunque el share sea de otro autor. La convergencia periódica de `ReconcilePendingNotes` incluye también `reconcileRestrictedShareNotes` (lote de 20 notas con shares `restricted` por cursor keyset) y `reconcileLinkShareNotes` (lote de 20 notas con shares `link` por cursor keyset para barrer `anyone` residual de la política anterior), como red de seguridad si el hook se pierde o si un miembro conecta/desconecta Drive después: lee `identity.oauth_connections` en vivo y concede `reader` automáticamente en el siguiente tick que procese la nota (puede tardar más con muchas notas; no requiere cambios en Auth). Las revocaciones usan primero el `drive_permission_id` persistido y solo caen al correo Google guardado si el ID falta o Drive lo rechaza como inválido (400/404); 404 es idempotente, 403/5xx dejan `failed` y se reintentan. El cliente real omite `pageToken` vacío (fix del 403 `pageTokenExpired` en listados por ID vacío). Para cambiar de modalidad `Link ↔ Restricted` (409 `already_shared` si se intenta un segundo share), se hace `DELETE /notes/shared/{sharedNoteId}` + `POST /notes/{id}/share`: `Link → Restricted` barre el `anyone` residual (por ID almacenado o barrido de ID vacío, nunca por correo) y concede `reader` solo a los correos Google de miembros, sin volver a otorgar `anyone`; `Restricted → Link` revoca los permisos individuales obsoletos por ID, conserva al owner, no concede `anyone` y barre cualquier `anyone` residual antiguo; `anyone` solo permanece en notas `public`. La transición no se marca `in_sync` hasta aplicarse en Drive y los fallos parciales quedan `failed`/`pending` para reintento. No hace falta re-compartir manualmente.

## Invocación (Front / Otros Servicios)

- **Pantalla:** `GroupNotesTab` (`front/lib/features/groups/group_notes_tab.dart`). Botón **Compartir una nota** → `_shareFlow`: carga `GET /notes/me`, abre `_ShareNoteDialog` con selector **Link** / **Restricted** (por defecto `link`) y los textos compartidos `NotesSharingService.linkModeDescription` / `restrictedModeDescription` → `NotesSharingService.shareNote`.
- **Cliente:** `front/lib/core/services/notes_sharing_service.dart`: valida modo, `POST {notesApiBaseUrl}/notes/<noteId>/share` con `Authorization: Bearer ${SessionManager.token}` y `Content-Type: application/json`, body `{group_id, access_mode}`, timeout 15 s, vía `AuthedHttp.run`. `SharedGroupNote` parsea `access_mode`, `shared_note_id`, `permission_sync_status`, `link_url` y el perfil público del autor del listado del grupo (`author_public_id`, `author_display_name`, `author_photo_url`) más `can_unshare`; expone `isLink`/`isRestricted`. No existe `user_id` en el DTO.
- **Respuesta y UI:** exige 201 y `shared_note_id` (ignora el `link_url` del POST); lo guarda en el mapa en memoria `_sharedByMe[noteId]` y recarga la lista. Errores: 403 → "No tienes permiso (403). Debes ser miembro del grupo." No escribe en Drift. En cada tarjeta, `GroupNotesTab` muestra un badge del modo (`Link`/`Restricted`), la identidad pública del autor (`GroupNoteAuthor`, clickable al perfil público si hay `author_public_id` válido) y, **solo si el vínculo es `link`**, un **control compacto de copia** (`NeobrutalistButton` con icono de copiar y texto corto `Copiar` / `Copiando…`, tooltip y semántica `Copiar enlace`, snackbar `Enlace copiado.` y error `No se pudo copiar el enlace.`), sin bloque de URL visible ni `SelectableText`; resuelve la URL con `resolveNoteLink(note.noteId, serverUrl: note.linkUrl)` (`front/lib/core/services/note_links.dart`), prefiriendo el `link_url` válido del listado y cayendo a `buildNoteLink(note.noteId)` (`<origen>/notes/<uuid>`) si falta o no es válido; en `restricted` nunca se muestra enlace ni copia. No se agregó hoja nativa de compartir (`share_plus`). Si `permission_sync_status` es `failed` o `pending`, la tarjeta muestra un badge visible de permiso Drive fallido/pendiente. El botón **Dejar de compartir** aparece si `can_unshare` del backend es verdadero (autor de la nota o admin del grupo) o si el vínculo se creó en esta sesión (`_sharedByMe`), usando el `shared_note_id` del backend tras recargar (ver [DELETE /notes/shared/{id}](../Delete/DELETE-notes-shared-sharedNoteId.md)).
- `NotesApi.shareNote` (`front/lib/features/notes/notes_api.dart:180-213`): solo la usa `front/test/cross_service_e2e_test.dart`.
- **Otros microservicios:** No se encontró invocación del share HTTP; Social no comparte notas, solo notifica cambios de membresía por el RPC interno `ReconcileGroupPermissions`.
- **Tests/scripts:** `back/social/test/cross_service_e2e_test.go:731` (tag `crossservice`, procesos reales Auth/Notes/Social); `scripts/test-notes-e2e.py:145-146,152`.

## Flujo

1. `main.go:207` → `RequireAuth` (`auth_middleware.go:91`).
2. `NoteHandler.Share` (`note_handler.go:717`): `validateNoteID`, bind del body.
3. `NoteService.Share` → `WithNoteLock` → `shareLocked`.
4. `GetByID`, autor; Social gRPC `IsMember`/`IsAdmin`/`CanShareNotes` (síncrono, 5 s).
5. `ListByNote` + `ComputeDesiredDrivePermissions` → para `restricted`: Social gRPC `GetMembers` + SELECT en `identity.oauth_connections`; para `link`: sin permiso público nuevo, solo barrido de `anyone` residual.
6. `SharedStore.Create`.
7. `syncDrivePermissions` → para `restricted` Drive `GrantPermission`; para `public` sin `anyone`, `GrantLinkPermission`; para `link` nunca `GrantLinkPermission`, solo barrido residual (`revokeAnyonePermission` por ID o barrido de ID vacío); `UpsertManagedPermission` (síncrono, token del autor vía Identity gRPC `GetOAuthToken`).
8. Respuesta 201.

Finalmente devuelve `201 {shared_note_id}` (y `link_url` opcional solo en `link` con origen configurado), y la pestaña de notas del grupo utiliza ese resultado para recordar (solo en memoria) qué vínculo creó el usuario, permitir "Dejar de compartir" y recargar la lista del grupo, de donde toma `link_url` para el control compacto de copia y los datos públicos del autor.

### Duplicados (409 en vez de no-op)

Se eligió `409 Conflict` controlado y no un no-op silencioso por coherencia con el contrato (`agentApiContract2.md` §3 usa 409 para "ya guardado" / "ya likeado"): el cliente recibe `{"error":{"code":"already_shared","message":"Este apunte ya está compartido en este grupo"}}` y lo muestra tal cual. No se crea fila ni se tocan permisos de Drive. En gRPC (`ShareNote`) el mismo caso es `codes.AlreadyExists`.

## Tests

| Archivo:línea | Prueba | Qué comprueba | Tipo |
| --- | --- | --- | --- |
| `back/notes/internal/handler/http/note_handler_test.go:386` | `TestHandlerShareAndGroupNotes` | Share 201 y aparece en la lista del grupo | Unitaria (memoria) |
| `note_handler_test.go` | `TestGroupNoteLinkURLOnlyForLinkShares` | `link_url` solo en Link con origen configurado; omitido en Restricted y sin origen (POST y listado) | Unitaria (memoria) |
| `back/notes/internal/config/config_test.go` | `TestLoadPublicNotesAppURL` | `PUBLIC_NOTES_APP_URL` se carga desde entorno | Unitaria |
| `back/notes/internal/service/note_links_test.go` | `TestGroupNoteLinkURL` | Validación de origen y UUID canónico; omisión sin origen o con valor inválido | Unitaria |
| `note_handler_test.go:680` | `TestAccessModeLinkVsRestricted` | Diferencia de lectura link/restricted | Unitaria |
| `note_handler_test.go:1063` | `TestHandlerShareRestrictedGrantsDrive` | Restricted otorga permisos en Drive mock | Unitaria |
| `audit_fixes_test.go:172` | `TestHandlerOneofValidation400` | `access_mode` inválido → 400 | Unitaria |
| `back/notes/internal/service/note_service_test.go:470,529,548,564` | `TestShareAndAccessControl`, `TestShareForbiddenIfNotAuthor`, `TestShareForbiddenIfNotMember`, `TestShareInvalidAccessMode` | Reglas de servicio | Unitaria |
| `note_service_test.go` | `TestShareRestrictedGrants`, `TestShareRestrictedDedup`, `TestShareRestrictedSkipsBlankEmails`, `TestShareRestrictedMemberError`, `TestShareRestrictedPartialFailureConvergesLater`, `TestShareRestrictedEmptyGroup`, `TestShareRestrictedAuthorOnce`, `TestShareLinkNoGrants`, `TestNormalizeEmails` | Permisos por correo; Link no otorga permisos | Unitaria |
| `service/drive_emails_test.go:29,74,102,126,176,205,246` | `TestRestrictedUsesGoogleEmailsNotAppEmails`, `TestRestrictedMemberWithoutDriveIsSkipped`, `TestRestrictedDedupGoogleEmails`, `TestLinkThenRestrictedGrantsOnlyGoogleEmailWithoutAnyone`, `TestRestrictedUnshareRevokesGoogleEmail`, `TestRestrictedDirectoryErrorFailsClosed`, `TestDriveEmailDirectoryComposite` | Usa el correo de Google Drive, omite miembros sin Drive, Link→Restricted no deja `anyone`, falla cerrado | Unitaria |
| `service/permission_state_test.go:14,59` | `TestSharePersistsDesiredStatePermissions`, `TestShareLinkDoesNotPersistAnyoneOrGrantPublicAcl` | Estado deseado en BD; Link no persiste `anyone` ni otorga ACL público | Unitaria |
| `service/drive_permissions_test.go:14,75,336,412,449,550` | `TestComputeDesiredDrivePermissions`, `TestLinkShareDoesNotGrantAnyoneAndKeepsPublicAcl`, `TestPublicCreateFailsWhenGrantFailsAndLinkShareNeverGrants`, `TestRestrictedSharePersistsEmailPermissionIDs`, `TestRestrictedShareFiltersMalformedEmails`, `TestShareCancellationPersistsIntentionAndPreservesExistingGroup` | Cálculo y persistencia de permisos; solo `public` otorga `anyone`; Link nunca | Unitaria |
| `back/notes/internal/handler/grpc/server_test.go:345,382` | `TestShareNoteLinkAndRestrictedThenUnshare`, `TestShareNoteByNonMemberIsPermissionDenied` | Equivalente gRPC (bufconn) | Unitaria gRPC |
| `back/notes/test/e2e_social_notes_test.go:306,396,427` | `TestE2EShareRestrictedThenUnshareAllCleansUp`, `TestE2EShareFailClosedWhenSocialDown`, `TestE2EShareNotMemberIsPermissionDenied` | Share vía gRPC contra un Social **HTTP falso** (`SocialHTTPAdapter`), Drive mock, stores en memoria | E2E (bufconn) |
| `back/social/test/cross_service_e2e_test.go:125` | `TestCrossServiceMembershipLifecycle` | Share `restricted` entre procesos reales con Postgres aislado | E2E (`-tags=crossservice`) |
| `front/test/group_notes_tab_test.dart:255` | `compartir (link) refresca y permite dejar de compartir` | Flujo de UI con `MockClient` | Widget |
| `back/notes/internal/service/group_permission_reconcile_test.go` | `TestReconcileGroupPermissionsJoinLeaveIdempotent`, `TestReconcileGroupPermissionsDirectoryErrorMarksFailed`, `TestReconcileGroupPermissionsDriveErrorPropagates`, `TestReconcilePendingNotesConvergesRestrictedSharesInSync`, `TestOwnerGoogleEmailExcludedFromManagedAcl`, `TestOwnerResolverErrorPropagates`, `TestReconcileGroupPermissionsInvalidGroup` | Alta/baja automática de permisos Drive por membresía, idempotencia, fallo visible y reintento, convergencia periódica, exclusión del correo Drive del autor y propagación de error del resolver | Unitaria (Drive fake/mock, no Drive real) |
| `back/notes/internal/service/drive_emails_test.go` | `TestDriveEmailDirectoryConnectedDriveEmailDelegatesWhenSupported` | Delegación opcional de `ConnectedDriveEmail` (con y sin soporte del store, propagación de error) | Unitaria (stores falsos) |
| `back/notes/internal/handler/grpc/server_test.go` | `TestReconcileGroupPermissions*` (`WithoutInternalKey...`, `WithUserJWT...`, `WithInvalidInternalKey...`, `RejectsInvalidGroup`, `WithInternalKeyConverges`) | Auth interna `x-internal-key`, `InvalidArgument` y convergencia de permisos en altas/bajas | Unitaria gRPC (bufconn, Drive fake) |
| `back/social/internal/service/group_service_test.go` | `TestNotesGRPCReconcileGroupPermissionsSendsInternalKey`, `TestJoinNotifiesNotesReconciler`, `TestReconcileFailureDoesNotBreakMembershipChange`, `TestAccountDeletionNotifiesNotesReconcilerWithoutToken`, `TestKickBanCleanSharedNotes`, `TestLeaveWithoutCleanupDoesNotCallNotes` | Social notifica cambios de membresía a Notes (gRPC con clave interna), fallo best-effort no rompe la operación, limpieza opcional preservada | Unitaria (bufconn/cliente falso) |
| `front/test/group_notes_sharing_modes_test.dart:188,541` | `Link muestra copiar compacto sin URL visible; Restricted no tiene copia`, `modal de compartir usa la misma política Link/Restricted` | UI de modos y copia compacta; textos consistentes entre modales | Widget (HTTP falso) |
| `back/notes/internal/service/drive_permission_revocation_test.go:667,768,916,994,1076,1175` | `TestLinkToRestrictedSwitchRemovesAnyonePermission`, `TestRestrictedToLinkSwitchRemovesIndividualsKeepsOwner`, `TestLegacyAnyoneSweepByReconcilerRetriesAndIsolatesRestricted`, `TestLegacyAnyoneSweepFailurePersistsFailedAndRetries`, `TestLegacyAnyoneStoredIDInvalidFallsBackToEmptySweep`, `TestLinkAnyoneSweepMemoInvalidation` | Cambios Link↔Restricted sin `anyone`; barrido residual `anyone` por reconciliador, persistencia `failed`, fallback 400/404 y memoización | Unitaria (Drive fake) |
| `front/test/group_notes_sharing_modes_test.dart` | `Link muestra copiar compacto sin URL visible; Restricted no tiene copia`, `autor Link sin código ni nombre muestra fallback estático y no navega`, `prefiere link_url del backend para Link y Restricted ignora link_url`, `link_url ajeno o inválido cae al enlace local de Pillán`, `fallo de permisos Drive de Restricted se muestra visible`, `can_unshare del backend permite retirar sin depender de user_id`, `un no autor no ve Dejar de compartir aunque un user_id legacy coincida`, `SharedGroupNote.fromJson parsea autor público y can_unshare sin UUID`, `respuesta legacy sin access_mode no muestra enlace ni retiro`, `modal de compartir usa la misma política Link/Restricted` | UI de modos, copia compacta, precedencia/validación de `link_url`, badge de fallo, `can_unshare`, DTO de autor seguro y compatibilidad legacy | Widget/unitario (HTTP falso) |
| `front/test/group_note_author_test.dart` | `muestra nombre y foto; hover, tooltip y clic en nombre/avatar navegan al perfil`, `sin onOpenProfile abre PublicProfileScreen con el código público`, `sin código público usa fallback estático con nombre e iniciales`, `código inválido (UUID) nunca habilita navegación ni muestra el UUID`, `sin nombre ni código muestra «Autor» y avatar de respaldo`, `código válido sin nombre conserva fallback «Autor código» clicable` | Identidad pública del autor, hover, accesibilidad, navegación y fallbacks | Widget |
| `front/test/note_links_test.dart` | `resolveNoteLink` (`prefiere link_url válido...`, `ignora link_url inválido...`, `fallback respeta webOrigin...`, `rechaza IDs...`) | Resolución de URL de backend con validación y fallback local | Unitario |
| `back/notes/internal/service/drive_permission_revocation_test.go` | `TestMemberWithoutDriveReadsViaSigmaThenLaterConnectGrantsAndLeaveRevokes`, `TestLinkToRestrictedSwitchRemovesAnyonePermission`, `TestRestrictedToLinkSwitchRemovesIndividualsKeepsOwner`, `TestRevokePrefersStoredPermissionIDAndProtectsOwnerAndPeers`, `TestRevokeBlankIDFallsBackToStoredGoogleEmail`, `TestRevokeInvalidIDFallsBackToGoogleEmail`, `TestRevokeEmailPermissionEdgeCases`, `TestRevokeTransientFailurePersistsFailedAndConverges`, `TestRevoke403DoesNotFallBackToEmail`, `TestRemoveMemberByKickBanReconcileStillRevokes` | Sin Drive lee en Sigma sin error de sync y al conectar recibe `reader`; revocación por ID con fallback; fallos `failed` y convergencia; cambios Link↔Restricted limpian ACL | Unitaria (Drive fake/fake directorio) |
| `back/notes/internal/drive/permission_revoke_test.go` | `TestRealRevokePermissionByIDEmptyIDOmitsEmptyPageTokenAndPaginates`, `TestRealRevokePermissionPaginatesSkipsOwnerAndCaseInsensitiveEmail`, `TestRealRevokePermissionNotFoundAndBlankEmailAreIdempotent`, `TestRealRevokePermissionByIDInvalid400IsTypedForFallback`, `TestRealGrantPermissionPolicy`, `TestMockRevokePermissionByIDLogsNominalAsEmailRevoke` | Cliente HTTP falso: `pageToken` vacío omitido, paginación, 404 idempotente, correo vacío, error 400 tipado, políticas `user/reader` y `anyone/reader` | Unitaria (transporte HTTP falso) |

Las pruebas de Drive usan dobles/fakes que verifican llamadas, estados e idempotencia; no validan OAuth ni permisos contra Google Drive real (requieren credenciales reales y no se ejecutaron). Guía práctica de validación manual: [COMUN §8](../COMUN-notes.md#8-validación-manual-pendiente-en-google-drive-real).
