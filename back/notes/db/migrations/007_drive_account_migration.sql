-- 007: trazabilidad de archivos por cuenta Google Drive para migración
-- multi-cuenta (A -> B -> C -> A) sin duplicados ni pérdida de shares.
--
-- Cada nota (y cada adjunto) conserva su UUID en Postgres y registra en qué
-- cuenta Google Drive (external_account_email) vive cada external_file_id
-- conocido. Así:
--   1. ReconcileDriveDeletions omite notas cuyo archivo actual vive en otra
--      cuenta Drive aún no migrada (evita falsos borrados al cambiar A -> B).
--   2. Al migrar A -> B se sube a B conservando UUID, shared_notes y
--      attachment.ID (syncDrivePermissions converge los ACL en B en silencio).
--   3. Al volver a una cuenta previa (A -> B -> C -> A) se recupera el
--      external_file_id previo de esa cuenta y se actualiza in-place en Drive.

BEGIN;

CREATE TABLE IF NOT EXISTS notes.drive_file_locations (
    owner_user_id uuid NOT NULL,
    entity_type varchar(20) NOT NULL CHECK (entity_type IN ('note', 'attachment')),
    entity_id uuid NOT NULL,
    drive_account_email varchar(255) NOT NULL,
    external_file_id varchar(255) NOT NULL,
    file_url varchar(500),
    is_current boolean NOT NULL DEFAULT false,
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (entity_type, entity_id, drive_account_email)
);

CREATE INDEX IF NOT EXISTS idx_drive_file_locations_owner_current
    ON notes.drive_file_locations (owner_user_id, is_current)
    WHERE is_current = true;

CREATE UNIQUE INDEX IF NOT EXISTS idx_drive_file_locations_entity_current
    ON notes.drive_file_locations (entity_type, entity_id)
    WHERE is_current = true;

COMMIT;
