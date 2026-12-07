# POST /notes/{id}/ai/ask

Tutor de IA sobre un apunte (tarea 5_4_3). El estudiante pregunta sobre **un** apunte y recibe una explicación basada en su contenido. Ruta interna del backend Notes (`:8082`). Desde el navegador: `POST https://ti3-brojas.dev.censei.cl/api-notes/notes/<id>/ai/ask` ([prefijos](../COMUN-notes.md#1-rutas-internas-y-prefijos-externos)). No tiene equivalente gRPC.

Flujo: **Flutter → Notes → AI (`POST /ai/note-tutor`, interno) → Gemini**. Notes es el responsable de los permisos y de leer el apunte; el cliente nunca envía el contenido del apunte.

## Req

- **Registro:** `back/notes/cmd/server/main.go:288` → `protected.POST("/notes/:id/ai/ask", tutor.Ask)`. Handler `back/notes/internal/handler/http/note_tutor_handler.go:34` (`Ask`); servicio `back/notes/internal/service/note_tutor.go:82` (`NoteTutorService.Ask`).
- **Autenticación:** `RequireAuth`. Ver [COMUN §2](../COMUN-notes.md#2-autenticación-http). El `Authorization` del usuario se reenvía al servicio de IA, que cuenta la cuota por el `user_id` de ese JWT.
- **Permiso:** el mismo que `GET /notes/{id}`: la lectura pasa por `NoteService.Get` → `hasReadAccess` (autor, `public`, share `link`, share `restricted` + miembro del grupo). Sin acceso → el mismo 404 que un apunte inexistente y **ninguna llamada a la IA**.
- **Contenido:** siempre la versión guardada en Drive (`NoteService.Get`). Si supera `AI_NOTE_TUTOR_MAX_CONTEXT_CHARS` (40 000 caracteres por defecto) se recorta sin partir caracteres, preferentemente en un salto de línea, cerrando un bloque de código o `$$` abierto; la respuesta lo informa (`context_truncated`) y la IA recibe la indicación explícita de que el contexto está incompleto.
- **Path:** `id` UUID del apunte (no UUID → 404 `not_found`).
- **Body** (JSON, máx. 1 MiB; **campos desconocidos → 400**, p. ej. un `content` enviado por el cliente):

```json
{
  "question": "¿Por qué se usa una integral definida en este ejercicio?",
  "history": [
    { "role": "user", "content": "¿Qué es una integral definida?" },
    { "role": "assistant", "content": "Según el apunte, ..." }
  ]
}
```

- `question`: obligatoria, 1–2000 caracteres tras recortar espacios.
- `history`: opcional. Conversación **temporal** de la pantalla (no se guarda en ningún lado). Roles `user`/`assistant`; vacíos se descartan; se conservan los **últimos 10 intercambios**; cada pregunta previa se acota a 2000 caracteres y cada respuesta previa a 8000.

## Res

**200 OK**

```json
{
  "note_id": "11111111-1111-4111-8111-111111111111",
  "answer": "Según el apunte, ...\n\n**Explicación complementaria: esta información no está desarrollada en el apunte.**\n...",
  "provider": "gemini",
  "context_truncated": false,
  "context_chars": 5321,
  "context_total_chars": 5321,
  "history_turns_used": 1,
  "answer_truncated": false,
  "remaining": 18
}
```

- `answer`: Markdown con LaTeX (`$...$`, `$$...$$`). Lo que no proviene del apunte va en una sección que empieza con **«Explicación complementaria: esta información no está desarrollada en el apunte.»**
- `provider`: `gemini` o `mock` (servicio de IA sin clave; respuesta simulada).
- `context_truncated` / `context_chars` / `context_total_chars`: si la IA trabajó con una versión parcial del apunte y cuánto recibió.
- `answer_truncated`: la respuesta alcanzó el máximo de tokens de salida.
- `remaining`: preguntas que le quedan al usuario en la ventana de 1 hora.

**Errores** (formato `{"error":{"code","message"}}`)

| HTTP | `error.code` | Condición | ¿Llama a la IA? |
| --- | --- | --- | --- |
| 400 | `bad_request` | JSON inválido o con campos no admitidos | No |
| 400 | `question_required` / `question_too_long` | Pregunta vacía o > 2000 caracteres | No |
| 400 | `invalid_history` | Rol distinto de `user`/`assistant` en el historial | No |
| 404 | `not_found` | Apunte inexistente, privado sin acceso o id no UUID (idéntico a `GET /notes/{id}`) | No |
| 404 | `note_unavailable` | El archivo no se puede leer en Drive | No |
| 410 | `note_deleted` | El autor lo borró (y el solicitante podía verlo) | No |
| 403 | `forbidden` | OAuth de Drive del autor ausente/revocado | No |
| 422 | `note_empty` | El apunte no tiene contenido | No |
| 413 | `payload_too_large` | Cuerpo > 1 MiB | No |
| 429 | `rate_limited` (+ `retry_after_seconds`, cabecera `Retry-After`) | Cuota individual del tutor agotada (20/h por usuario) | Sí (rechazada por AI antes de Gemini) |
| 503 | `ai_unavailable` | Servicio de IA caído, sin `AI_SERVICE_URL`, mal configurado (JWT/clave interna) o Gemini no disponible | — |
| 504 | `ai_timeout` | La IA no respondió a tiempo | Sí |
| 502 | `ai_provider_error` | Gemini no generó respuesta (bloqueada, vacía, inválida) | Sí |
| 502 | `internal_error` | Drive caído (mismo catálogo que `GET /notes/{id}`) | No |
| 401 / 423 / 503 | ver [COMUN §2](../COMUN-notes.md#2-autenticación-http) | Middleware | No |

Los mensajes nunca incluyen detalles internos, claves ni trazas.

## Configuración (Notes)

| Variable | Defecto | Uso |
| --- | --- | --- |
| `AI_SERVICE_URL` | vacío (Compose: `http://ai:8084`; k8s: `http://ai:8084`) | Base del servicio de IA. Vacío = tutor desactivado (503). |
| `AI_TUTOR_TIMEOUT` | `42s` | Espera máxima por la IA (IA ≤ 41 s + Drive ≤ 15 s < 60 s del ingress). |
| `AI_NOTE_TUTOR_MAX_CONTEXT_CHARS` | `40000` | Caracteres del apunte enviados a la IA. |
| `INTERNAL_API_KEY` | — | Se envía como `X-Internal-Key` a la IA. |

Sin persistencia: no escribe en Postgres (no usa `ai.conversations`/`ai.messages`) ni requiere migraciones.

Ver también: [POST /ai/note-tutor](../../AI/Post/POST-ai-note-tutor.md).
