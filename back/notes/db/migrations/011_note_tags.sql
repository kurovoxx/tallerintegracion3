-- Etiquetas normalizadas para apuntes. El contenido permanece en Drive;
-- las etiquetas son metadatos consultables del servicio Notes.
BEGIN;

CREATE TABLE IF NOT EXISTS notes.note_tags (
    note_id uuid NOT NULL REFERENCES notes.notes(id) ON DELETE CASCADE,
    tag varchar(32) NOT NULL CHECK (tag ~ '^[[:alnum:]_]+$'),
    PRIMARY KEY (note_id, tag)
);

CREATE INDEX IF NOT EXISTS idx_note_tags_tag_note
    ON notes.note_tags (tag, note_id);

COMMIT;
