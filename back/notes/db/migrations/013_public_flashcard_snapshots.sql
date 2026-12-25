-- Migración notes 013 (enlaces públicos de flashcards):
--   Copias inmutables de sets de flashcards para el visor web estático.
--   Las imágenes de las tarjetas se embeben como data URLs para que el visor
--   no dependa de Google Drive ni de la sesión del autor.
--
-- Apply to an existing database initialized with docker/postgres/init.sql.
-- Keep this migration aligned with the NOTES SERVICE section of that file.

BEGIN;

-- token es opaco e impredecible; set_id/author_id son referencias lógicas sin
-- FK para que el enlace sobreviva a cambios o al borrado del set original.
CREATE TABLE IF NOT EXISTS notes.public_flashcard_snapshots (
    token text PRIMARY KEY,
    set_id uuid NOT NULL,
    author_id uuid NOT NULL,
    title varchar(120) NOT NULL,
    cards jsonb NOT NULL DEFAULT '[]'::jsonb,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_public_flashcard_snapshots_set_id
    ON notes.public_flashcard_snapshots (set_id);
CREATE INDEX IF NOT EXISTS idx_public_flashcard_snapshots_author_id
    ON notes.public_flashcard_snapshots (author_id);

COMMIT;
