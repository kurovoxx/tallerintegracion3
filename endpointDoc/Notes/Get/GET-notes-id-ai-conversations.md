# GET /notes/{id}/ai/conversations

Historial del tutor de IA del **usuario autenticado** en **un** apunte (5_4_3), ordenado por última actividad (más reciente primero). Ruta interna de Notes (`:8082`); desde el navegador: `/api-notes/notes/<id>/ai/conversations`.

## Req

- **Registro:** `back/notes/cmd/server/main.go` → `protected.GET("/notes/:id/ai/conversations", tutor.ListConversations)`. Servicio `NoteTutorService.ListConversations` (`back/notes/internal/service/note_tutor.go`).
- **Autenticación:** `RequireAuth` ([COMUN §2](../COMUN-notes.md#2-autenticación-http)). El usuario sale del JWT.
- **Permiso:** acceso de lectura **vigente** al apunte (`NoteService.CheckReadable`: autor, `public`, `link`, `restricted` + miembro), sin descargar Drive. Sin acceso → mismo 404 que un apunte inexistente; borrado → 410.

## Res

**Query (opcional):** `limit` (entero positivo; por defecto 20, máximo 50) y `cursor` (opaco, el `next_cursor` de la página anterior). Paginación *keyset* por `(updated_at, id)`: ninguna conversación antigua se pierde ni se repite entre páginas.

**200 OK**:

```json
{
  "conversations": [
    { "id": "3333…", "note_id": "1111…", "title": "¿Qué es una integral definida?", "message_count": 6, "created_at": "2026-12-07T23:01:30Z", "updated_at": "2026-12-07T23:05:12Z" }
  ],
  "next_cursor": "MTc2NTE…"
}
```

`next_cursor` solo aparece si hay más conversaciones (más antiguas). Lista vacía → `"conversations": []`. Nunca incluye conversaciones de otros usuarios ni de otros apuntes.

| HTTP | `error.code` | Condición |
| --- | --- | --- |
| 400 | `bad_request` | `cursor` mal formado o `limit` no entero positivo |
| 404 | `not_found` | Apunte inexistente o sin acceso (zero-knowledge) |
| 410 | `note_deleted` | Apunte eliminado |
| 503 | `ai_history_unavailable` | Migración notes 009 no aplicada |
| 500 | `internal_error` | Fallo de Postgres |
