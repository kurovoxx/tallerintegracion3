# DELETE /notes/shared/{sharedNoteId}

Retira un vínculo nota↔grupo (`notes.shared_notes`) y vuelve a calcular los permisos de Drive con los shares que quedan, revocando lo que sobra. Ruta interna del backend Notes (`:8082`). Desde el navegador: `DELETE https://ti3-brojas.dev.censei.cl/api-notes/notes/shared/<sharedNoteId>` ([prefijos](../COMUN-notes.md#1-rutas-internas-y-prefijos-externos)). Equivalente gRPC: `NotesService/UnshareNote`.

## Req

- **Registro:** `back/notes/cmd/server/main.go:211` → `protected.DELETE("/notes/shared/:sharedNoteId", h.Unshare)`. Handler `back/notes/internal/handler/http/note_handler.go:747-766` (`Unshare`).
- **Autenticación:** `RequireAuth` (`main.go:192`). Ver [COMUN §2](../COMUN-notes.md#2-autenticación-http).
- **Permiso:** autor de la nota, o admin del grupo del vínculo según Social `IsAdmin` (`back/notes/internal/service/note_service.go:2425-2433`).
- **Path:** `sharedNoteId` = `id` de `notes.shared_notes` (el `shared_note_id` que devolvió el share), **no** el id de la nota. No UUID → 404 `not_found` "compartición no encontrado" (`validateUUIDParam`, `note_handler.go:152-158`, `L758-760`).
- **Query / body:** no tiene.

## Res

**204 No Content**, sin body (`note_handler.go:765`). También 204 si la nota ya no existe (se limpia el vínculo huérfano, `note_service.go:2417-2422`) y aunque Drive falle.

**Errores**

| HTTP | `error.code` | Condición |
| --- | --- | --- |
| 403 | `forbidden` "Acceso denegado" | No es el autor ni admin del grupo (`note_service.go:2430-2432`) |
| 404 | `not_found` "compartición no encontrada" | El vínculo no existe (o ya se retiró) (`L2397-2399`, `L2410-2412`) |
| 500 | `internal_error` | Social no responde a `IsAdmin` (`L2426-2429`) o fallo de Postgres al leer/borrar (`L2394-2396`, `L2435-2437`) |
| 401 / 423 / 503 | ver [COMUN §2](../COMUN-notes.md#2-autenticación-http) | Middleware |

**Efectos antes de responder** (bajo `pg_advisory_xact_lock` por nota, `back/notes/internal/repository/shared_repository.go:43`):

1. `DELETE` de la fila en `notes.shared_notes` (`note_service.go:2435`; `shared_repository.go:176`).
2. Marca como `pending` los permisos administrados de la nota (`MarkManagedPermissionsPending`, `L2441`), para que el reconciliador tenga un disparador si lo siguiente falla.
3. Recalcula el estado deseado con los shares restantes (`ComputeDesiredDrivePermissions`, `L2445-2454`; para grupos `restricted` consulta Social `GetMembers` y `identity.oauth_connections`).
4. `syncDrivePermissions` con el token del autor: revoca lo que ya no tiene vía de acceso. Para permisos nominales usa primero el `drive_permission_id` persistido (`RevokePermissionByID`); si el ID falta o Drive lo rechaza como inválido/inexistente (400/404/not-found) cae a `RevokePermission` por el **correo Google guardado** en `PrincipalKey` (nunca el correo de registro Sigma). Un 403/5xx no dispara fallback: se propaga y deja `failed` para reintento. El `anyone` se revoca por su permission ID almacenado o, si el ID falta/Drive responde 400/404, con el barrido de ID vacío (`revokeAnyonePermission`); nunca por correo. Si se retiró un share `link` o queda algún `link`, se ejecuta además el barrido de `anyone` residual (`sweepLegacyAnyone`); `anyone` solo se conserva si la nota es `public`. Un 404 de Drive cuenta como ya revocado; sin identidad no se llama a Drive; nunca se revoca al autor ni a otros miembros con acceso vigente; borra las filas obsoletas de `notes.drive_managed_permissions`. Los correos que siguen teniendo acceso por otro grupo se conservan. `RealDriveClient` envía `pageToken` solo si no está vacío (corrige el 403 `pageTokenExpired` que dejaba filas `failed` en cada tick) y trata 404 de listado/borrado como idempotente. Si el barrido falla, persiste una fila `anyone` con `drive_permission_id` nulo en `failed` y no se marca `in_sync` hasta aplicarlo.

Si el paso 3 o 4 falla, el vínculo queda borrado igualmente, los permisos quedan `pending`/`failed` y responde 204.

**Cambio de modalidad Link ↔ Restricted:** como `POST /notes/{id}/share` rechaza duplicados `(note, group)` con 409, el cambio se hace retirando el vínculo con este DELETE y volviendo a compartir. `Link → Restricted` barre cualquier `anyone/reader` residual (por su permission ID almacenado o por barrido de ID vacío si falta o Drive responde 400/404, nunca por correo) y deja solo permisos nominales `reader` de miembros con Drive; nunca vuelve a otorgar `anyone`. `Restricted → Link` elimina los permisos individuales obsoletos por su ID, conserva al owner, **no otorga `anyone`** y también barre cualquier `anyone` residual antiguo. `anyone/reader` (`allowFileDiscovery=false`) solo permanece cuando la nota tiene `visibility=public`. Restringir nunca conserva acceso `anyone` residual.

**Segundo plano:** el reconciliador (cada 30 s, `reconcileManagedPermissions` `note_service.go:2907`) termina de revocar lo pendiente. Ver [COMUN §5](../COMUN-notes.md#5-ciclo-de-vida-de-los-permisos-de-drive).

## Invocación (Front / Otros Servicios)

- **Pantalla:** `GroupNotesTab` (`front/lib/features/groups/group_notes_tab.dart`). Botón **Dejar de compartir** → diálogo "Dejar de compartir" / **Retirar** → `_unshare` → `NotesSharingService.unshare`. El botón se muestra si el vínculo se creó en esta sesión (`_sharedByMe`, mapa en memoria) o si el backend expone `can_unshare=true` en `GET /groups/{id}/notes` (autor de la nota o admin del grupo); el frontend ya no depende de `user_id`, que no existe en el DTO. Un no autor no ve la acción salvo que el backend lo marque como admin; un `user_id` legacy en la respuesta se ignora.
- **Cliente:** `front/lib/core/services/notes_sharing_service.dart:266-279`: `DELETE {notesApiBaseUrl}/notes/shared/<sharedNoteId>` con `Authorization: Bearer ${SessionManager.token}`, timeout 12 s, vía `AuthedHttp.run`. Acepta 204 y también 404 como éxito.
- **Respuesta:** borra la entrada de `_sharedByMe` y recarga la lista. No escribe en Drift.
- **Otros microservicios:** No se encontró invocación HTTP. Internamente `NoteService.UnshareAll` (usado por `POST /notes/unshare-all`) llama a `NoteService.Unshare` para cada vínculo propio; Social también notifica cambios de membresía mediante el RPC interno `ReconcileGroupPermissions` ([doc](../Grpc/GRPC-notes-ReconcileGroupPermissions.md)).
- **Tests/scripts:** `scripts/test-notes-e2e.py:150-151`. Frontend: `front/test/group_notes_sharing_modes_test.dart` (`can_unshare del backend permite retirar sin depender de user_id`; `un no autor no ve Dejar de compartir aunque un user_id legacy coincida`).

## Flujo

1. `main.go:211` → `RequireAuth` (`auth_middleware.go:91`).
2. `NoteHandler.Unshare` (`note_handler.go:747`): `validateUUIDParam`.
3. `NoteService.Unshare` (`note_service.go:2389`): `SharedStore.GetByID` (`service/store_pg.go:121` → `shared_repository.go:90`) → `WithNoteLock` → `unshareLocked` (`L2405`).
4. `GetByID` nota; si no es el autor, Social gRPC `IsAdmin` (`back/notes/internal/service/social_grpc_adapter.go:70`, síncrono, 5 s).
5. `SharedStore.Delete` → `MarkManagedPermissionsPending` → `ListByNote` → `ComputeDesiredDrivePermissions` → `syncDrivePermissions` (Drive síncrono).
6. Respuesta 204.

Finalmente devuelve `204`, y la pestaña de notas del grupo utiliza ese resultado para olvidar el vínculo y recargar la lista de notas compartidas.

## Tests

| Archivo:línea | Prueba | Qué comprueba | Tipo |
| --- | --- | --- | --- |
| `back/notes/internal/handler/http/note_handler_test.go:386` | `TestHandlerShareAndGroupNotes` | Comparte y luego retira por HTTP (DELETE en `L438`) | Unitaria (memoria) |
| `back/notes/internal/handler/http/audit_fixes_test.go:144` | `TestHandlerInvalidUUID404` | `/notes/shared/no-uuid` → 404 (`L160`) | Unitaria |
| `back/notes/internal/service/note_service_test.go:470` | `TestShareAndAccessControl` | Share y `Unshare` por el autor (`L519`) | Unitaria |
| `back/notes/internal/service/drive_permissions_test.go:38` | `TestUnsharePreservesOtherGroupPermissions` | Conserva permisos de otros grupos | Unitaria (Drive mock) |
| `drive_permissions_test.go:75` | `TestLinkShareDoesNotGrantAnyoneAndKeepsPublicAcl` | Link no otorga `anyone`; la nota pública conserva su ACL público | Unitaria |
| `drive_permissions_test.go:242,271` | `TestUnshareDatabaseFailurePreservesShare`, `TestUnshareDriveFailureConvergesLater` | Fallo de BD conserva el share; fallo de Drive converge después | Unitaria |
| `drive_permissions_test.go:480` | `TestUnshareRevokesNominalPermissionAndClearsRow` | Revoca por ID/correo según política y borra la fila | Unitaria |
| `service/drive_emails_test.go:168` | `TestRestrictedUnshareRevokesGoogleEmail` | Revoca el correo de Google Drive | Unitaria |
| `service/permission_state_test.go:84` | `TestUnshareWithoutDirectoryConvergesWhenSocialRecovers` | Social caído → converge al volver | Unitaria |
| `back/notes/internal/handler/grpc/server_test.go:345` | `TestShareNoteLinkAndRestrictedThenUnshare` | Compartir y retirar vía gRPC (bufconn) | Unitaria gRPC |
| `back/notes/cmd/server/router_contract_test.go:15` | `TestHTTPRouterContract` | Ruta registrada; sin token → 401 | Unitaria |
| `front/test/group_notes_tab_test.dart:255` | `compartir (link) refresca y permite dejar de compartir` | Pulsa DEJAR DE COMPARTIR con `MockClient` | Widget |
| `back/notes/internal/service/drive_permission_revocation_test.go:180` | `TestRevokePrefersStoredPermissionIDAndProtectsOwnerAndPeers` | Revoca por `drive_permission_id` persistido, mantiene owner y miembros vigentes, elimina la fila | Unitaria (Drive fake envuelto) |
| `drive_permission_revocation_test.go:253,296` | `TestRevokeBlankIDFallsBackToStoredGoogleEmail`, `TestRevokeInvalidIDFallsBackToGoogleEmail` (400/404) | Fallback al correo Google guardado solo si falta/invalidan el ID; nunca correo Sigma | Unitaria (Drive fake) |
| `drive_permission_revocation_test.go:350,415,492` | `TestRevokeEmailPermissionEdgeCases`, `TestRevokeTransientFailurePersistsFailedAndConverges`, `TestRevoke403DoesNotFallBackToEmail` | Sin identidad no llama Drive; 404 idempotente; 5xx/403 dejan `failed` y reintentan por ID sin fallback | Unitaria (Drive fake) |
| `drive_permission_revocation_test.go:667,768` | `TestLinkToRestrictedSwitchRemovesAnyonePermission`, `TestRestrictedToLinkSwitchRemovesIndividualsKeepsOwner` | Cambio de modalidad vía `Unshare`+`Share`: barre `anyone` residual o elimina permisos individuales sin tocar owner y sin volver a otorgar `anyone` | Unitaria (Drive fake) |
| `drive_permission_revocation_test.go:916,994,1076,1175` | `TestLegacyAnyoneSweepByReconcilerRetriesAndIsolatesRestricted`, `TestLegacyAnyoneSweepFailurePersistsFailedAndRetries`, `TestLegacyAnyoneStoredIDInvalidFallsBackToEmptySweep`, `TestLinkAnyoneSweepMemoInvalidation` | Barrido de `anyone` residual de Link en reconciliador, persistencia `failed`, fallback 400/404 a barrido de ID vacío y memoización invalidada | Unitaria (Drive fake) |
| `back/notes/internal/drive/permission_revoke_test.go:26,70,111,138,157,197` | `TestRealRevokePermissionByIDEmptyIDOmitsEmptyPageTokenAndPaginates`, `TestRealRevokePermissionPaginatesSkipsOwnerAndCaseInsensitiveEmail`, `TestRealRevokePermissionNotFoundAndBlankEmailAreIdempotent`, `TestRealRevokePermissionByIDInvalid400IsTypedForFallback`, `TestRealGrantPermissionPolicy`, `TestMockRevokePermissionByIDLogsNominalAsEmailRevoke` | Cliente HTTP falso: `.PageToken` omitido si vacío (fix `pageTokenExpired`), paginación, 404 idempotente, correo vacío no-op, error 400 tipado, política ACL | Unitaria (transporte HTTP falso) |
| `front/test/group_notes_sharing_modes_test.dart:388,415` | `can_unshare del backend permite retirar sin depender de user_id`; `un no autor no ve Dejar de compartir aunque un user_id legacy coincida` | Retiro persistente gobernado por `can_unshare` del backend (autor/admin) y ocultamiento a no autor | Widget (HTTP falso) |

No hay prueba directa en el código revisado del caso "admin del grupo retira el share de otro autor" ni del 403 por HTTP.

Las pruebas de Drive usan fakes/mocks o transporte HTTP falso; no certifican OAuth ni ACL contra Google Drive real. Validación manual pendiente en [COMUN §8](../COMUN-notes.md#8-validación-manual-pendiente-en-google-drive-real).
