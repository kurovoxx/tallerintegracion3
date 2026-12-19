# GET /groups/:id/notes

Microservicio `notes`; ruta del router de producción.

## Req

- JWT HS256 en `Authorization: Bearer <access_token>`; identidad extraída del token.
- Permiso: Miembro del grupo.
- Entrada: Path id UUID; cursor?, limit?.

## Res

- 200 `{notes:[...], next_cursor:""}`. Cada elemento de `notes` incluye la metadata de la nota (`id`, `title`, `visibility`, `likes_count`, `is_liked`, `version`, `created_at`, `updated_at`), `can_unshare` (bool, siempre presente: `true` si el solicitante es el autor de la nota o admin del grupo según Social) y, cuando existe perfil público resuelto por Identity para el autor, `author_public_id`, `author_display_name` y `author_photo_url` (data URL de imagen `data:image/...;base64,...`, miniatura de hasta 120 000 caracteres). **No se expone `user_id` ni correo ni UUID interno del autor.** Los campos `author_*` son best-effort y se omiten si Identity no responde o no hay resolvedor. Cuando existe vínculo con el grupo se agregan los metadatos del share: `access_mode` (`link` \| `restricted`), `shared_note_id` (UUID de `notes.shared_notes`) y `permission_sync_status` (`pending` \| `in_sync` \| `failed`). Solo para `access_mode=link` y si `PUBLIC_NOTES_APP_URL` es un origen válido, incluye además `link_url` (`<origen>/notes/<uuid>`); en `restricted`, o sin origen configurado, el campo se omite para conservar el contrato anterior.
- 404 UUID inválido; 403 no miembro; 500 DB/Social.
- `401` por token ausente/inválido/expirado, antes del handler. Errores con forma `{"error":{"code":"not_found","message":"Nota no encontrada"}}`; ver [catálogo común](../documentation/docHector.md#autenticación-y-errores).

Ejemplo de respuesta (IDs y fechas ilustrativos, campos del contrato real):

```json
{
  "notes": [
    {
      "id": "11111111-1111-4111-8111-111111111111",
      "title": "Álgebra",
      "visibility": "private",
      "likes_count": 2,
      "is_liked": false,
      "version": 3,
      "created_at": "2026-10-22T12:00:00Z",
      "updated_at": "2026-10-22T12:00:00Z",
      "can_unshare": true,
      "author_public_id": "a8kp92mqwx7r",
      "author_display_name": "Ana Pérez",
      "author_photo_url": "data:image/png;base64,AAAA",
      "access_mode": "restricted",
      "shared_note_id": "66666666-6666-4666-8666-666666666666",
      "permission_sync_status": "in_sync"
    }
  ],
  "next_cursor": ""
}
```

El ejemplo es un vínculo `restricted`, por lo que no incluye `link_url`. Para un vínculo `link` con `PUBLIC_NOTES_APP_URL=https://ti3-brojas.dev.censei.cl` la misma entrada agrega `"link_url": "https://ti3-brojas.dev.censei.cl/notes/11111111-1111-4111-8111-111111111111"` (la URL usa el origen configurado en el backend y la ruta autenticada `/notes/<uuid>`, nunca `/n/<token>`).

## Flujo

`ListGroupNotes` → `ListGroupNotePairs`. Devuelve metadata de la nota, `can_unshare`, `author_*` (resueltos en un solo lote por página con Identity `LookupUsers` vía `PublicProfileClient.LookupPublicProfiles`, sanitizando `public_id` válido, nombre visible ≤100 runas y foto data URL de imagen ≤120 000 caracteres; se descartan correo y UUID), el vínculo con el grupo (`access_mode`, `shared_note_id`, `permission_sync_status`) y, solo para `link` con origen configurado, `link_url`. El frontend (`SharedGroupNote` sin `user_id`) usa `access_mode` para mostrar un control compacto de copia solo cuando el vínculo es `link` (nunca en `restricted`), `permission_sync_status` para señalar fallos/pendientes de Drive, `can_unshare` (más el fallback de share creado en la sesión) para habilitar «Dejar de compartir» tras recargar sin depender de `user_id`, y `author_public_id`/`author_display_name`/`author_photo_url` para renderizar `GroupNoteAuthor` (nombre/foto o fallback `Autor <código>`/`Autor`); con `author_public_id` válido, nombre y avatar abren el perfil público mediante `openPublicProfile`. La URL de copia se resuelve con `resolveNoteLink(note.noteId, serverUrl: note.linkUrl)` (`front/lib/core/services/note_links.dart`): prefiere el `link_url` del backend si es `http`/`https` y apunta exactamente a `/notes/<uuid>` del mismo apunte; si falta o es inválido cae a `buildNoteLink` (`<origen>/notes/<uuid>`; en web el origen actual y en nativo Pillán). `PUBLIC_NOTES_APP_URL` se documenta en [COMUN §1](../COMUN-notes.md#1-rutas-internas-y-prefijos-externos).

`is_liked` indica si el solicitante ya dio like; se resuelve en lote para toda la página (`InteractionsForNotes` → una consulta, no una por nota) y permite dar/quitar like desde la pestaña de notas del grupo con `POST/DELETE /notes/{id}/like` (un miembro del grupo tiene acceso de lectura aunque la nota sea privada y `restricted`). No incluye `content` ni adjuntos; gRPC sí expone `NoteWithShare`. `GET /notes/:id` no devuelve `access_mode`; este listado y `GET /notes/:id/access` sí.

Se pagina el store con keyset sobre el orden total `(is_admin_note DESC, shared_at DESC, id DESC)` y cada página se reordena por admin, likes y fecha; no promete un ranking global entre páginas. Antes el cursor comparaba solo `shared_at`: omitía comparticiones con el mismo instante e ignoraba `is_admin_note` (2 de 6 alcanzables en la prueba PG).

Fuentes: `back/notes/cmd/server/main.go`, `internal/handler/http/` y `internal/service/` dentro de `back/notes`.

## Tests

- Handler/router: `TestHandlerShareAndGroupNotes`; `TestListGroupNotesOrdering`; `TestListGroupNotesEmitsShareMetadata` (`back/notes/internal/handler/http/note_handler_test.go`, verifica `access_mode`, `shared_note_id` y `permission_sync_status` para Link y Restricted y la desaparición del listado tras retirar el share); `TestGroupNoteLinkURLOnlyForLinkShares` (emite `link_url` solo en Link con origen configurado, lo omite en Restricted y sin origen); `TestListGroupNotesAuthorProfileAndCanUnshare` (perfil público del autor en un lote por página, sin `user_id`/UUID/correo, `can_unshare` para autor y admin, omisión de `author_*` sin resolvedor). Config/servicio: `TestLoadPublicNotesAppURL` (`internal/config/config_test.go`), `TestGroupNoteLinkURL` (`internal/service/note_links_test.go`), `TestAuthorPublicProfiles_SanitizaYBatchea`, `TestAuthorPublicProfiles_NilEmptyYErrorDegradan`, `TestAuthorPublicID_GuardadosYPublicos`, `TestAuthorPublicID_IdentityCaido_Degrada` (`internal/service/author_public_ids_test.go`), `TestListGroupNotesAuthorProfileAndCanUnshare` (handler).
- Dominio: `ListGroupNotePairs` ejercitado por `TestListGroupNotesPaginationAndOrdering` (gRPC); gRPC no incluye `link_url`.
- PostgreSQL real: `internal/repository/shared_pagination_integration_test.go` (`TestSharedListByGroupKeysetTiesAndAdmin`).
- E2E: `scripts/test-notes-e2e.py` pagina 5 comparticiones con `limit=2` sin omisiones.
- Frontend (widget/unitario, HTTP falso): `front/test/note_links_test.dart` (`resolveNoteLink`: precedencia de `link_url`, validación y fallback), `front/test/group_notes_sharing_modes_test.dart` (`Link muestra copiar compacto sin URL visible; Restricted no tiene copia`, `autor Link sin código ni nombre muestra fallback estático y no navega`, `prefiere link_url del backend para Link y Restricted ignora link_url`, `link_url ajeno o inválido cae al enlace local de Pillán`, `fallo de permisos Drive de Restricted se muestra visible`, `can_unshare del backend permite retirar sin depender de user_id`, `un no autor no ve Dejar de compartir aunque un user_id legacy coincida`, `SharedGroupNote.fromJson parsea autor público y can_unshare sin UUID`, `respuesta legacy sin access_mode no muestra enlace ni retiro`, `modal de compartir usa la misma política Link/Restricted`), `front/test/group_note_author_test.dart` (foto/nombre, clic en nombre y avatar, hover, tooltip, semántica, fallbacks, código inválido/UUID rechazado y `openPublicProfile` por defecto).
- Alcance de integración y E2E: [matriz de cobertura](../../../documentation/notes_api_matrix.md).
