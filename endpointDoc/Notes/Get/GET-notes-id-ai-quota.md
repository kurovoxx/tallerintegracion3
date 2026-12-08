# GET /notes/{id}/ai/quota

Preguntas disponibles del **usuario autenticado** al tutor de IA (5_4_3). El límite es **por usuario y por hora** (ventana deslizante de 1 h), no por conversación ni por apunte. Ruta interna de Notes (`:8082`); desde el navegador: `/api-notes/notes/<id>/ai/quota`.

## Req

- **Registro:** `protected.GET("/notes/:id/ai/quota", tutor.Quota)`; servicio `NoteTutorService.Quota`.
- **Autenticación:** `RequireAuth`. El usuario sale del JWT; no acepta identificadores de usuario.
- **Permiso:** acceso de lectura vigente al apunte desde el que se abre el tutor (`CheckReadable`, sin Drive); sin acceso → mismo 404 que un apunte inexistente.
- **Funcionamiento:** Notes reenvía el JWT del usuario a `GET {AI_SERVICE_URL}/ai/note-tutor/quota` con `X-Internal-Key`. **No consume cupo ni llama a Gemini.** `Cache-Control: no-store`.

## Res

**200 OK**:

```json
{ "limit": 20, "remaining": 19, "retry_after_seconds": 0, "next_slot_seconds": 3412, "window_seconds": 3600 }
```

- `retry_after_seconds`: segundos hasta poder volver a preguntar (solo > 0 si `remaining` es 0).
- `next_slot_seconds`: segundos hasta que se libere el próximo cupo usado (0 si no hay ninguno usado en la última hora).

| HTTP | `error.code` | Condición |
| --- | --- | --- |
| 404 | `not_found` | Apunte inexistente o sin acceso |
| 410 | `note_deleted` | Apunte eliminado |
| 503 | `ai_unavailable` | Servicio de IA no disponible o respuesta no válida (nunca se devuelve un valor estimado) |

La respuesta de `POST /notes/:id/ai/ask` incluye además `limit` junto a `remaining`.

**Nota:** el contador vive en memoria del servicio `ai` (por proceso): reiniciar `ai` lo vuelve a 20 y, con varias réplicas de `ai`, cada una cuenta por separado.
