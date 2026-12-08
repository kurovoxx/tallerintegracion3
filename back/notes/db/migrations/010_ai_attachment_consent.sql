-- Migración notes 010 (5_4_3, tutor multimodal):
--   1. Consentimiento por usuario, exclusivo del Tutor IA, para enviar a
--      Google Gemini los PDF e imágenes de los apuntes (la conversión
--      PDF → Markdown no lo usa).
--   2. Columna ai_messages.attachments: estados de los adjuntos usados por
--      cada respuesta del tutor (solo metadatos, nunca contenido ni base64).
--
-- Numeración: Development ya tiene 008_public_note_snapshots.sql; al integrar,
-- la migración del historial del tutor (hoy 008_ai_tutor_conversations.sql)
-- pasa a 009 y esta queda en 010. No reutiliza ningún número.
--
-- Apply to an existing database initialized with docker/postgres/init.sql.
-- Keep this migration aligned with the NOTES SERVICE section of that file.
--
-- Una fila por usuario. El consentimiento está vigente solo si revoked_at es
-- NULL y consent_version coincide con la versión del aviso que usa Notes (un
-- aviso nuevo exige volver a aceptar). Revocar conserva la fila con
-- revoked_at. Sin FK a identity.users (esquemas separados): la fila se borra
-- en AccountDeletionCleanup junto con el historial del tutor.

BEGIN;

CREATE TABLE IF NOT EXISTS notes.ai_attachment_consents (
    user_id uuid PRIMARY KEY,
    consent_version varchar(32) NOT NULL CHECK (char_length(consent_version) > 0),
    granted_at timestamptz NOT NULL DEFAULT now(),
    revoked_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- Requiere la migración del historial del tutor (008_ai_tutor_conversations,
-- que pasará a 009 al integrar Development).
ALTER TABLE notes.ai_messages
    ADD COLUMN IF NOT EXISTS attachments jsonb
    CHECK (attachments IS NULL OR jsonb_typeof(attachments) = 'array');

COMMIT;
