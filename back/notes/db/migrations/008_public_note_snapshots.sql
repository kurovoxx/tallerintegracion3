-- Apply to an existing database initialized with docker/postgres/init.sql.
-- Keep this migration aligned with the NOTES SERVICE section of that file.
BEGIN;

-- Copias inmutables para enlaces públicos servidos por el visor estático.
-- Sin FK a notes.notes: el enlace debe permanecer disponible aunque el apunte
-- cambie de visibilidad o se borre localmente. attachments es un JSONB con
-- binarios embebidos como data URLs.
CREATE TABLE IF NOT EXISTS notes.public_note_snapshots (
    token text PRIMARY KEY,
    note_id uuid NOT NULL,
    author_id uuid NOT NULL,
    title varchar(300) NOT NULL,
    content text NOT NULL,
    attachments jsonb NOT NULL DEFAULT '[]'::jsonb,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_public_note_snapshots_note_id
    ON notes.public_note_snapshots (note_id);
CREATE INDEX IF NOT EXISTS idx_public_note_snapshots_author_id
    ON notes.public_note_snapshots (author_id);

COMMIT;
