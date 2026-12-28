-- Migración notes 014 (flashcards tipo diagrama):
--   Las tarjetas pueden ser estándar (anverso/reverso) o diagrama (una
--   imagen con zonas interactivas). El tipo es por tarjeta, así un set puede
--   mezclar tarjetas normales y de diagrama en cualquier orden.
--
-- hotspots guarda un arreglo JSON con las zonas interactivas de la tarjeta:
--   [{"id":"...","x":0.4,"y":0.3,"dx":0.1,"dy":-0.05,"text":"Markdown"}]
-- x/y son el punto de anclaje sobre la imagen normalizado de 0 a 1; dx/dy
-- son el desplazamiento normalizado del bloque de texto respecto al anclaje.
-- La imagen del diagrama reutiliza front_image_file_id/front_image_url.
--
-- Apply to an existing database initialized with docker/postgres/init.sql.
-- Keep this migration aligned with the NOTES SERVICE section of that file.

BEGIN;

ALTER TABLE notes.study_flashcards
    ADD COLUMN IF NOT EXISTS card_type varchar(20) NOT NULL DEFAULT 'standard'
        CHECK (card_type IN ('standard', 'diagram'));
ALTER TABLE notes.study_flashcards
    ADD COLUMN IF NOT EXISTS hotspots jsonb NOT NULL DEFAULT '[]'::jsonb;

ALTER TABLE notes.study_flashcards
    DROP CONSTRAINT IF EXISTS study_flashcards_hotspots_array_check;
ALTER TABLE notes.study_flashcards
    ADD CONSTRAINT study_flashcards_hotspots_array_check CHECK (
        jsonb_typeof(hotspots) = 'array'
    );

-- Una tarjeta diagrama necesita su imagen base y al menos una zona.
ALTER TABLE notes.study_flashcards
    DROP CONSTRAINT IF EXISTS study_flashcards_diagram_check;
ALTER TABLE notes.study_flashcards
    ADD CONSTRAINT study_flashcards_diagram_check CHECK (
        card_type <> 'diagram'
        OR (
            front_image_file_id IS NOT NULL
            AND CASE
                WHEN jsonb_typeof(hotspots) = 'array'
                THEN jsonb_array_length(hotspots) > 0
                ELSE false
            END
        )
    );

COMMIT;
