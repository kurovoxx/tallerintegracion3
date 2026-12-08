# POST /notes/{id}/ai/ask

Tutor de IA sobre un apunte (tarea 5_4_3). El estudiante pregunta sobre **un** apunte y recibe una explicación basada en su contenido. Ruta interna del backend Notes (`:8082`). Desde el navegador: `POST https://ti3-brojas.dev.censei.cl/api-notes/notes/<id>/ai/ask` ([prefijos](../COMUN-notes.md#1-rutas-internas-y-prefijos-externos)). No tiene equivalente gRPC.

Flujo: **Flutter → Notes → AI (`POST /ai/note-tutor`, interno) → Gemini**. Notes es el responsable de los permisos y de leer el apunte; el cliente nunca envía el contenido del apunte.

## Req

- **Registro:** `back/notes/cmd/server/main.go:288` → `protected.POST("/notes/:id/ai/ask", tutor.Ask)`. Handler `back/notes/internal/handler/http/note_tutor_handler.go:34` (`Ask`); servicio `back/notes/internal/service/note_tutor.go:82` (`NoteTutorService.Ask`).
- **Autenticación:** `RequireAuth`. Ver [COMUN §2](../COMUN-notes.md#2-autenticación-http). El `Authorization` del usuario se reenvía al servicio de IA, que cuenta la cuota por el `user_id` de ese JWT.
- **Permiso:** el mismo que `GET /notes/{id}`: la lectura pasa por `NoteService.Get` → `hasReadAccess` (autor, `public`, share `link`, share `restricted` + miembro del grupo). Sin acceso → el mismo 404 que un apunte inexistente y **ninguna llamada a la IA**.
- **Contenido:** siempre la versión guardada en Drive (`NoteService.Get`). Si supera `AI_NOTE_TUTOR_MAX_CONTEXT_CHARS` (40 000 caracteres por defecto) se recorta sin partir caracteres, preferentemente en un salto de línea, cerrando un bloque de código o `$$` abierto; la respuesta lo informa (`context_truncated`) y la IA recibe la indicación explícita de que el contexto está incompleto.
- **Path:** `id` UUID del apunte (no UUID → 404 `not_found`).
- **Header opcional:** `X-Idempotency-Key` (1–128 caracteres ASCII visibles; Flutter envía un UUID por pregunta y lo reutiliza al reintentar). Un reintento con la misma clave y la misma pregunta devuelve el intercambio ya guardado (`replayed: true`) **sin llamar a la IA**; misma clave con otra pregunta → 409.
- **Body** (JSON, máx. 1 MiB; **campos desconocidos → 400**, p. ej. `content` o `user_id` enviados por el cliente):

```json
{
  "question": "¿Por qué se usa una integral definida en este ejercicio?",
  "conversation_id": "33333333-3333-4333-8333-333333333333"
}
```

- `question`: obligatoria, 1–2000 caracteres tras recortar espacios.
- `conversation_id`: opcional. Ausente → se **crea una conversación nueva** con este primer intercambio (título = la pregunta, ≤ 60 caracteres). Presente → debe ser del usuario y de **este** apunte (si no, 404 `conversation_not_found`).
- `history`: **deprecado e ignorado** (compatibilidad con clientes anteriores). El contexto que recibe la IA son los **últimos 10 intercambios guardados** de esa conversación (mensajes acotados a 2000/8000 caracteres); el historial completo se conserva.

**Historial persistente (migración notes 008):** pregunta y respuesta se guardan juntas en `notes.ai_messages` y **solo si la IA respondió** (un 503, timeout o corte no deja nada a medias ni crea conversaciones vacías). La llamada a la IA y el guardado no se cancelan si el cliente se desconecta: la respuesta queda en el historial. Una pregunta a la vez por conversación.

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
  "remaining": 18,
  "conversation": { "id": "3333…", "note_id": "1111…", "title": "¿Por qué se usa una integral definida…", "message_count": 4, "created_at": "…", "updated_at": "…" },
  "user_message": { "id": "…", "conversation_id": "3333…", "role": "user", "content": "…", "created_at": "…" },
  "assistant_message": { "id": "…", "conversation_id": "3333…", "role": "assistant", "content": "…", "created_at": "…" },
  "replayed": false
}
```

- `answer`: Markdown con LaTeX (`$...$`, `$$...$$`). Lo que no proviene del apunte va en una sección que empieza con **«Explicación complementaria: esta información no está desarrollada en el apunte.»**
- `provider`: `gemini` o `mock` (servicio de IA sin clave; respuesta simulada).
- `context_truncated` / `context_chars` / `context_total_chars`: si la IA trabajó con una versión parcial del apunte y cuánto recibió.
- `answer_truncated`: la respuesta alcanzó el máximo de tokens de salida.
- `remaining`: preguntas que le quedan al usuario en la ventana de 1 hora (ausente si `replayed`).
- `conversation` / `user_message` / `assistant_message`: el intercambio guardado y la conversación actualizada (`user_id` nunca se expone).
- `replayed`: `true` si era un reintento ya guardado (no se llamó a la IA).

**Errores** (formato `{"error":{"code","message"}}`)

| HTTP | `error.code` | Condición | ¿Llama a la IA? |
| --- | --- | --- | --- |
| 400 | `bad_request` | JSON inválido o con campos no admitidos | No |
| 400 | `question_required` / `question_too_long` | Pregunta vacía o > 2000 caracteres | No |
| 400 | `invalid_request_id` | `X-Idempotency-Key` no válida | No |
| 404 | `conversation_not_found` | Conversación inexistente, ajena, de otro apunte, id mal formado o borrada mientras se respondía | No |
| 409 | `conversation_busy` | Ya hay una pregunta en curso en esa conversación (en cualquier réplica: turno en Postgres, `busy_until`/`busy_token`, 90 s) | No |
| 409 | `conflict` | Misma `X-Idempotency-Key` con otra pregunta u otra conversación | No |
| 503 | `ai_history_unavailable` | Migración notes 008 no aplicada | No |
| 500 | `ai_history_save_failed` | La IA respondió pero el intercambio no se pudo guardar (no queda nada a medias) | Sí |
| 404 | `not_found` | Apunte inexistente, privado sin acceso o id no UUID (idéntico a `GET /notes/{id}`) | No |
| 404 | `note_unavailable` | El archivo no se puede leer en Drive | No |
| 410 | `note_deleted` | El autor lo borró (y el solicitante podía verlo) | No |
| 403 | `forbidden` | OAuth de Drive del autor ausente/revocado | No |
| 422 | `note_empty` | El apunte no tiene contenido | No |
| 413 | `payload_too_large` | Cuerpo > 1 MiB | No |
| 429 | `rate_limited` (+ `retry_after_seconds`, cabecera `Retry-After`) | Cuota individual del tutor agotada (20/h por usuario) | Sí (rechazada por AI antes de Gemini) |
| 503 | `ai_overloaded` | Gemini con alta demanda (503 del proveedor) | Sí |
| 503 | `ai_unavailable` | Servicio de IA caído, sin `AI_SERVICE_URL`, mal configurado (JWT/clave interna) o Gemini no disponible (429 de la clave, 5xx, red) | — |
| 504 | `ai_timeout` | La IA no respondió a tiempo | Sí |
| 502 | `ai_provider_error` | Gemini no generó respuesta (bloqueada, vacía, inválida) | Sí |
| 502 | `internal_error` | Drive caído (mismo catálogo que `GET /notes/{id}`) | No |
| 401 / 423 / 503 | ver [COMUN §2](../COMUN-notes.md#2-autenticación-http) | Middleware | No |

Los mensajes nunca incluyen detalles internos, claves ni trazas.

## Configuración (Notes)

| Variable | Defecto | Uso |
| --- | --- | --- |
| `AI_SERVICE_URL` | vacío (Compose: `http://ai:8084`; k8s: `http://ai:8084`) | Base del servicio de IA. Vacío = tutor desactivado (503). |
| `AI_TUTOR_TIMEOUT` | `42s` | Espera máxima por la IA (presupuesto total de la IA 41 s + Drive ≤ 15 s < 60 s del ingress). |
| `AI_NOTE_TUTOR_MAX_CONTEXT_CHARS` | `40000` | Caracteres del apunte enviados a la IA. |
| `INTERNAL_API_KEY` | — | Se envía como `X-Internal-Key` a la IA. |

Persistencia en `notes.ai_conversations` / `notes.ai_messages` (migración `back/notes/db/migrations/008_ai_tutor_conversations.sql`); no usa las tablas `ai.conversations`/`ai.messages` del esquema `ai`. Historial: [GET](../Get/GET-notes-id-ai-conversations.md), [GET una](../Get/GET-notes-id-ai-conversations-conversationId.md), [POST](POST-notes-id-ai-conversations.md), [DELETE](../Delete/DELETE-notes-id-ai-conversations-conversationId.md).

Ver también: [POST /ai/note-tutor](../../AI/Post/POST-ai-note-tutor.md).

## Tutor multimodal: PDF e imágenes del apunte

- **Body (opcional):** `attachment_ids` (ids elegidos tras una aclaración; Notes valida que sean adjuntos de ESTE apunte → si no, 400 `invalid_attachment`) y `attachments_mode` (`auto` por defecto | `text_only` si el usuario rechazó enviar archivos). El cliente nunca envía contenido de archivos (campos desconocidos → 400).
- **Flujo:** Notes lista los adjuntos del apunte (base) → elige los que la pregunta necesita (tipo, ordinal «segunda imagen», etiqueta «Imagen 2», nombre o texto alternativo; sin llamadas extra a Gemini) → exige consentimiento vigente → descarga de Drive con la cuenta del autor (caché local en memoria ~10 min, por usuario) → valida tipo real, tamaño y páginas → los envía a AI. Las referencias `attachment:<uuid>` del Markdown se sustituyen por «[Imagen 1 «nombre»: alt]».
- **Límites internos de Sigma Academy** (configurables, `NOTES_AI_TUTOR_*`): 10 adjuntos, 10 MB c/u, **10 MB por pregunta**, 100 páginas por PDF. No son límites de Google.
- **Historial:** la respuesta guarda en `ai_messages.attachments` (migración 010) los estados de los archivos (solo metadatos: id, etiqueta, nombre, tipo, estado, motivo; nunca contenido). `GET …/conversations/:id` los devuelve en cada mensaje del tutor (incluye `not_needed`), y un reintento con la misma `X-Idempotency-Key` devuelve los mismos `attachments`, `attachments_not_used` y `quota_cost`. Al preguntar de nuevo, Notes indica a la IA qué archivos usaron las respuestas anteriores (`used_attachments`), sin reenviarlos.
- **Respuesta 200 (extra):** `attachments` (estado de cada archivo necesario: `read`, `unreadable`, `too_large`, `too_many_pages`, `limit_exceeded`, `unsupported`, `not_sent_no_consent`, `not_sent_declined`, `not_sent_unavailable`, con `reason`), `attachments_not_used` y `quota_cost` (1, o 2 si se leyeron archivos). La IA recibe un manifiesto de los no enviados para no fingir que los leyó.

| HTTP | `error.code` | Condición | Consume cuota |
| --- | --- | --- | --- |
| 409 | `attachment_clarification_required` (+ `options`) | Varios archivos posibles | No |
| 409 | `attachment_consent_required` (+ `consent_version`, `attachments`) | Sin consentimiento vigente | No |
| 400 | `invalid_attachment` | `attachment_ids` ajeno al apunte | No |
| 429 | `rate_limited` | Con archivos hacen falta 2 unidades | No |

### Selección contextual de adjuntos (2026-12-08)

Antes de cobrar y sin llamadas extra a Gemini, Notes decide qué archivos necesita la pregunta:
1. **Referencia explícita** (tipo, ordinal, etiqueta «Imagen 2», nombre o texto alternativo).
2. **Seguimiento:** si una de las 3 respuestas más recientes de la conversación leyó archivos (estados guardados) y la pregunta busca un dato («¿qué fecha aparece?», «¿y el estado?», «¿en qué página?», «¿cuál es…?») o retoma términos que solo salieron de esos archivos, se **vuelven a enviar** esos archivos (su contenido no sigue disponible para Gemini entre turnos). Nunca se envían todos.
3. **Explicación de lo ya dicho** («explícame lo que acabas de responder», «¿por qué…?»): sin archivos, 1 unidad.
4. **Dato ausente del texto sin archivos activos:** 409 `attachment_clarification_required` con `reason: "maybe_in_files"` (elegir archivo o `text_only`), sin IA ni cuota.
