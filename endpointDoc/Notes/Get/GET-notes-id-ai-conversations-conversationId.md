# GET /notes/{id}/ai/conversations/{conversationId}

Recupera una conversación del tutor y una **página** de sus mensajes en orden cronológico (5_4_3). Por defecto, los más recientes; los anteriores se piden con `before`. Nunca se oculta ni altera ningún mensaje guardado.

## Req

- **Registro:** `protected.GET("/notes/:id/ai/conversations/:conversationId", tutor.GetConversation)`; servicio `NoteTutorService.GetConversation`.
- **Permiso:** acceso de lectura **vigente** al apunte (se vuelve a comprobar: una conversación guardada no da acceso a un apunte revocado) **y** conversación del usuario y de ese apunte.

## Res

**Query (opcional):** `limit` (por defecto 100, máximo 200) y `before` (opaco, el `before_cursor` de la página anterior).

**200 OK**:

```json
{
  "conversation": { "id": "3333…", "note_id": "1111…", "title": "…", "message_count": 4, "created_at": "…", "updated_at": "…" },
  "messages": [
    { "id": "…", "conversation_id": "3333…", "role": "user", "content": "…", "created_at": "…" },
    { "id": "…", "conversation_id": "3333…", "role": "assistant", "content": "…", "created_at": "…" }
  ],
  "has_more_before": true,
  "before_cursor": "bTEyMw"
}
```

`has_more_before: true` indica que hay mensajes más antiguos; se piden con `?before=<before_cursor>`.

| HTTP | `error.code` | Condición |
| --- | --- | --- |
| 400 | `bad_request` | `before` mal formado o `limit` no entero positivo |
| 404 | `not_found` | Apunte inexistente o sin acceso vigente |
| 404 | `conversation_not_found` | Conversación inexistente, ajena, de otro apunte o id mal formado (indistinguibles) |
| 410 | `note_deleted` | Apunte eliminado |
| 503 | `ai_history_unavailable` | Migración notes 009 no aplicada |
