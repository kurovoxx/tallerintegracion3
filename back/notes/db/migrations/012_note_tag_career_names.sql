-- Permite etiquetas de carreras con espacios, guiones y nombres extensos.
BEGIN;

ALTER TABLE notes.note_tags
    ALTER COLUMN tag TYPE varchar(100);

ALTER TABLE notes.note_tags
    DROP CONSTRAINT IF EXISTS note_tags_tag_check,
    DROP CONSTRAINT IF EXISTS note_tags_tag_length_check;

ALTER TABLE notes.note_tags
    ADD CONSTRAINT note_tags_tag_length_check
        CHECK (length(tag) BETWEEN 1 AND 100);

COMMIT;
