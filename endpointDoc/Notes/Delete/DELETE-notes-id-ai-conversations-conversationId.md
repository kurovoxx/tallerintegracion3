# DELETE /notes/{id}/ai/conversations/{conversationId}

Elimina una conversación del tutor **y todos sus mensajes** (ON DELETE CASCADE). No modifica el apunte (5_4_3).

- **Registro:** `protected.DELETE("/notes/:id/ai/conversations/:conversationId", tutor.DeleteConversation)`; servicio `NoteTutorService.DeleteConversation`.
- **Permiso:** la conversación debe ser del usuario y de ese apunte. **No** exige acceso vigente al apunte: el usuario puede borrar lo suyo aunque le hayan revocado el apunte (no expone su contenido).

**204 No Content**.

| HTTP | `error.code` | Condición |
| --- | --- | --- |
| 404 | `conversation_not_found` | Inexistente, ya borrada, ajena, de otro apunte o id mal formado |
| 503 | `ai_history_unavailable` | Migración notes 009 no aplicada |
| 500 | `internal_error` | Fallo de Postgres |

**Conservación:** las conversaciones no caducan mientras exista la cuenta; se borran con este endpoint, al eliminarse el apunte (cascada) o al **eliminarse definitivamente la cuenta**: `AccountDeletionCleanup` (gRPC, llamado por Auth) borra todas las conversaciones y mensajes del usuario antes de confirmar la limpieza; si falla, responde `PENDING` y Auth no borra la identidad hasta reintentar con éxito. Desde que se inicia el borrado, Notes rechaza nuevas escrituras del historial de esa cuenta.
