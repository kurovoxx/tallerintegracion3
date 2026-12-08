# POST /notes/{id}/ai/attachments/preview

Qué PDF e imágenes del apunte usaría una pregunta del Tutor IA (5_4_3, multimodal), **sin descargarlos, sin llamar a la IA y sin consumir cuota**. Flutter lo usa antes de preguntar para pedir aclaración o el consentimiento. La decisión final la vuelve a tomar `POST /notes/{id}/ai/ask`.

## Req

- **Registro:** `protected.POST("/notes/:id/ai/attachments/preview", tutor.PreviewAttachments)`; servicio `NoteTutorService.PreviewAttachments`.
- **Permiso:** lectura vigente del apunte (`CheckReadable`); sin acceso → 404 zero-knowledge. Si el apunte tiene adjuntos se lee el Markdown (Drive) para ordenar y etiquetar los insertados.
- **Body:** `{"question": "…", "conversation_id": "…"}` (`conversation_id` opcional; campos desconocidos → 400). Con `conversation_id` la selección es **contextual** (usa los archivos leídos en esa conversación), igual que `ask`.

## Res 200

```json
{
  "available": 3,
  "selected": [{ "id": "…", "label": "Imagen 1", "name": "circuito.png", "mime_type": "image/png", "size_bytes": 120344 }],
  "needs_clarification": false,
  "options": [],
  "page_hint": 0,
  "feature_available": true,
  "consent_granted": false,
  "consent_version": "2026-12-08.2",
  "quota_cost": 2,
  "reason": "follow_up"
}
```

`needs_clarification: true` + `options` cuando varios archivos encajan y nada permite elegir. `quota_cost` es estimado (2 si se enviarían archivos).

| HTTP | `error.code` | Condición |
| --- | --- | --- |
| 400 | `question_required` / `question_too_long` / `bad_request` | Pregunta vacía, larga o cuerpo inválido |
| 404 | `not_found` | Apunte inexistente o sin acceso |

`reason`: `explicit` (la pregunta nombra el archivo), `follow_up` (continúa con archivos ya leídos en la conversación) o `maybe_in_files` (el dato no está en el texto del apunte: se ofrece elegir un archivo o responder solo con el texto).

## GET /notes/{id}/ai/attachments/status

Al abrir el tutor: `{"available": 2, "feature_available": true, "consent_granted": false, "consent_version": "2026-12-08.2"}`. Solo base (sin Drive ni IA); mismo 404 que el resto del tutor. Flutter muestra la confirmación si `available > 0` y no hay consentimiento vigente.
