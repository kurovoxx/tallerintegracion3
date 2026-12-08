# GET · PUT · DELETE /notes/ai/attachment-consent

Consentimiento **por usuario** (no por apunte), **exclusivo del Tutor IA**, para enviar los PDF e imágenes de los apuntes a Google Gemini (proveedor externo de IA; el contenido se trata según sus condiciones). PDF → Markdown **no** lo usa . Persistido en `notes.ai_attachment_consents` (migración notes **010**). Sin consentimiento vigente **ninguna ruta del tutor envía archivos a Gemini**, aunque el cliente lo intente.

- **Registro:** `protected.GET|PUT|DELETE("/notes/ai/attachment-consent", …)`; servicio `NoteTutorService.ConsentStatus|GrantConsent|RevokeConsent`. Usuario siempre del JWT.

| Método | Body | Efecto |
| --- | --- | --- |
| GET | — | Estado (`Cache-Control: no-store`) |
| PUT | `{"version":"2026-12-08.2"}` | Acepta la versión del aviso mostrada. Si no coincide con la vigente → 409 `consent_version_outdated` (hay que volver a mostrar el aviso) |
| DELETE | — | Revoca (idempotente; conserva la fila con `revoked_at`) |

**200** (los tres): `{"available": true, "granted": true, "version": "2026-12-08.2", "accepted_version": "2026-12-08.2", "granted_at": "…", "revoked_at": null}`

| HTTP | `error.code` | Condición |
| --- | --- | --- |
| 400 | `bad_request` | Body inválido en PUT |
| 409 | `consent_version_outdated` | Versión del aviso desactualizada |
| 503 | `ai_attachments_unavailable` | Migración 010 no aplicada (PUT/DELETE) |

Vigente = fila con `revoked_at IS NULL` y `consent_version` igual a `TutorAttachmentConsentVersion`. Se borra en `AccountDeletionCleanup` (si falla → `PENDING`).
