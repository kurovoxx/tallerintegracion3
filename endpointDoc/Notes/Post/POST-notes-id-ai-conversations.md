# POST /notes/{id}/ai/conversations

Crea una conversación **vacía** del tutor en el apunte (título «Nueva conversación»). Flutter no la usa: crea la conversación con su primera pregunta en [POST /notes/{id}/ai/ask](POST-notes-id-ai-ask.md) sin `conversation_id`, para no dejar conversaciones vacías.

- **Registro:** `protected.POST("/notes/:id/ai/conversations", tutor.CreateConversation)`.
- **Permiso:** lectura vigente del apunte. **Body:** ninguno.

**201 Created** → la conversación (`id`, `note_id`, `title`, `message_count: 0`, fechas).

Errores: 404 `not_found` (sin acceso), 410 `note_deleted`, 503 `ai_history_unavailable`, 500 `internal_error`.
