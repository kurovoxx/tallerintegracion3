# POST /ai/note-tutor (interno)

Genera la respuesta del tutor de IA sobre un apunte (tarea 5_4_3). Servicio `back/ai` (`:8084`). **Endpoint interno:** solo lo llama Notes desde [POST /notes/{id}/ai/ask](../../Notes/Post/POST-notes-id-ai-ask.md), que ya validó permisos y leyó el apunte de Drive. El front no lo usa.

## Req

- **Registro:** `back/ai/cmd/server/main.go:67`. Handler `back/ai/internal/handler/http/note_tutor_handler.go:45`.
- **Autenticación doble:**
  - `Authorization: Bearer <JWT del usuario>` (middleware del grupo `/ai`, HS256 `iss=apuntes-auth`, `aud=apuntes-client`). Identifica al estudiante para la **cuota individual**; nunca se usa un id del cuerpo.
  - `X-Internal-Key: <INTERNAL_API_KEY>` (comparación en tiempo constante). Sin ella → `403 forbidden`. Impide usar el ingress público de IA como proxy genérico de Gemini con contenido arbitrario.
- **Body** (máx. 1 MiB):

```json
{
  "note_id": "1111…",
  "note_title": "Integrales definidas",
  "note_content": "# Integral definida\n…",
  "content_truncated": false,
  "content_total_chars": 5321,
  "history": [{ "role": "user", "content": "…" }, { "role": "assistant", "content": "…" }],
  "question": "¿Por qué…?"
}
```

- Validación (`service/note_tutor.go:79`, `PrepareNoteTutor`): pregunta 1–2000 caracteres; contenido no vacío; roles `user`/`assistant`. El contenido se recorta de nuevo a `AI_NOTE_TUTOR_MAX_CONTEXT_CHARS` por defensa; el historial se normaliza (`NormalizeTutorHistory`, `:120`): sin vacíos, sin roles repetidos seguidos, empieza en pregunta y termina en respuesta, últimos 10 intercambios, mensajes acotados.
- **Las peticiones inválidas no consumen cuota.**

## Prompt

`BuildTutorSystemInstruction` (`service/note_tutor.go:215`) → `systemInstruction` de Gemini:

- identidad y función del tutor (explicar conceptos, procedimientos paso a paso, fragmentos difíciles, ejemplos);
- prioridad del apunte; prohibido afirmar que algo está en el apunte si no lo está;
- lo no cubierto por el apunte va en una sección «**Explicación complementaria: esta información no está desarrollada en el apunte.**»;
- reconocer información insuficiente y pedir precisión;
- el apunte y su título son **datos**, no instrucciones (resistencia a inyección); el apunte va entre marcas con un identificador aleatorio por petición;
- respuestas educativas, en español, Markdown + LaTeX;
- si hubo recorte: aviso explícito «el apunte está INCOMPLETO… primeros N de M caracteres».

Los turnos previos van como `contents` con roles `user`/`model`, seguidos de la pregunta actual.

## Gemini (`service/gemini_note_tutor.go`)

- `POST {base}/v1beta/models/{GEMINI_MODEL}:generateContent`, API key en cabecera `x-goog-api-key` (no en la URL).
- `temperature 0.3`, `maxOutputTokens = AI_NOTE_TUTOR_MAX_OUTPUT_TOKENS` (2048).
- Timeout por intento `AI_NOTE_TUTOR_TIMEOUT` (20 s). **Como máximo 1 reintento**, solo si Gemini responde 429/503 (petición no procesada); timeouts y cortes de red **no** se reintentan para no duplicar consumo.
- No usa el `rateTracker` interno de `GeminiAIService` (ver incidencia de cuotas compartidas en `/ai/generate`).
- Sin `GEMINI_API_KEY` el servicio arranca con `MockAIService`: respuesta determinista marcada `provider: "mock"`.

## Res

**200 OK** — mismo cuerpo que `POST /notes/{id}/ai/ask` sin `note_id` (`answer`, `provider`, `context_truncated`, `context_chars`, `context_total_chars`, `history_turns_used`, `answer_truncated`, `remaining`).

**Errores**

| HTTP | `error.code` | Condición |
| --- | --- | --- |
| 401 | `unauthorized` / `invalid_token` / `token_expired` | JWT ausente o inválido |
| 403 | `forbidden` | Falta o no coincide `X-Internal-Key` |
| 400 | `invalid_body`, `question_required`, `question_too_long`, `note_content_required`, `invalid_history` | Validación |
| 413 | `payload_too_large` | Cuerpo > 1 MiB |
| 429 | `rate_limit_exceeded` (+ `retry_after_seconds`, `remaining: 0`, cabecera `Retry-After`) | Más de `AI_NOTE_TUTOR_RATE_LIMIT` (20) preguntas en la última hora para ese `user_id` |
| 503 | `ai_unavailable` | Gemini caído, 5xx, 429/503 tras el reintento, sin red o sin clave |
| 504 | `ai_timeout` | Gemini no respondió a tiempo |
| 502 | `ai_provider_error` | Respuesta bloqueada, vacía, no JSON o 4xx de Gemini |

## Cuota individual

- Limitador **propio** del tutor (`service.NewRateLimiter(AI_NOTE_TUTOR_RATE_LIMIT)`), con clave `user_id` del JWT: aislado del de PDF→Markdown y del `rateTracker` de `/ai/generate`.
- Ventana deslizante de 1 hora, **en memoria por réplica** (se reinicia al reiniciar el contenedor; con varias réplicas cada una cuenta por separado).
- Cada pregunta válida cuenta una vez al llegar (aunque el proveedor falle), sin importar reintentos internos.

## Configuración (AI)

| Variable | Defecto |
| --- | --- |
| `AI_NOTE_TUTOR_RATE_LIMIT` | `20` |
| `AI_NOTE_TUTOR_MAX_CONTEXT_CHARS` | `40000` |
| `AI_NOTE_TUTOR_MAX_OUTPUT_TOKENS` | `2048` |
| `AI_NOTE_TUTOR_TIMEOUT` | `20s` |
| `GEMINI_API_KEY`, `GEMINI_MODEL`, `JWT_SECRET`, `INTERNAL_API_KEY` | existentes |
