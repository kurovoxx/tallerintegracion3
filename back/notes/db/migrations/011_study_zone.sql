-- Migración notes 011 (Zona de estudio):
--   1. Temporizadores de estudio por usuario.
--   2. Sets privados de flashcards con repetición espaciada.
--   3. Sesiones de foco para el resumen diario/semanal.
--
-- Las imágenes de cada lado de una tarjeta viven en el Google Drive del
-- usuario (se suben con POST /notes/upload) y aquí solo se guarda su
-- external_file_id y file_url, igual que notes.note_attachments.
--
-- Apply to an existing database initialized with docker/postgres/init.sql.
-- Keep this migration aligned with the NOTES SERVICE section of that file.

BEGIN;

-- Marca de inicialización por usuario: los tres presets iniciales se crean
-- una sola vez, aunque el usuario los borre después.
CREATE TABLE IF NOT EXISTS notes.study_settings (
    user_id uuid PRIMARY KEY,
    defaults_seeded_at timestamptz NOT NULL DEFAULT now()
);

-- Temporizadores predefinidos y personalizados.
CREATE TABLE IF NOT EXISTS notes.study_timer_presets (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    name varchar(120) NOT NULL CHECK (char_length(btrim(name)) > 0),
    focus_minutes int NOT NULL CHECK (focus_minutes BETWEEN 1 AND 720),
    break_minutes int NOT NULL DEFAULT 5 CHECK (break_minutes BETWEEN 0 AND 180),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (user_id, name)
);

CREATE INDEX IF NOT EXISTS idx_study_timer_presets_user
    ON notes.study_timer_presets (user_id, created_at);

-- Sets privados. subject_id es una referencia lógica a academic.subjects
-- (esquemas separados); NULL significa "Sin curso".
CREATE TABLE IF NOT EXISTS notes.study_flashcard_sets (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    name varchar(120) NOT NULL CHECK (char_length(btrim(name)) > 0),
    subject_id uuid,
    last_studied_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_study_flashcard_sets_user
    ON notes.study_flashcard_sets (user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_study_flashcard_sets_subject
    ON notes.study_flashcard_sets (user_id, subject_id);

-- Tarjetas. front/back admiten Markdown y LaTeX. El estado SRS se calcula en
-- el backend con un algoritmo tipo Anki (new, learning, review, relearning).
CREATE TABLE IF NOT EXISTS notes.study_flashcards (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    set_id uuid NOT NULL REFERENCES notes.study_flashcard_sets(id) ON DELETE CASCADE,
    front_content text NOT NULL DEFAULT '',
    back_content text NOT NULL DEFAULT '',
    front_image_file_id varchar(255),
    front_image_url varchar(500),
    back_image_file_id varchar(255),
    back_image_url varchar(500),
    position int NOT NULL DEFAULT 0,
    state varchar(20) NOT NULL DEFAULT 'new'
        CHECK (state IN ('new', 'learning', 'review', 'relearning')),
    due_at timestamptz NOT NULL DEFAULT now(),
    interval_days double precision NOT NULL DEFAULT 0 CHECK (interval_days >= 0),
    ease_factor double precision NOT NULL DEFAULT 2.5
        CHECK (ease_factor BETWEEN 1.3 AND 4.0),
    repetitions int NOT NULL DEFAULT 0 CHECK (repetitions >= 0),
    lapses int NOT NULL DEFAULT 0 CHECK (lapses >= 0),
    last_reviewed_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_study_flashcards_set_position
    ON notes.study_flashcards (set_id, position, created_at);
CREATE INDEX IF NOT EXISTS idx_study_flashcards_due
    ON notes.study_flashcards (set_id, due_at)
    WHERE state <> 'new';
-- Una tarjeta debe tener al menos texto en un lado. Las imágenes solas se
-- permiten, pero no una tarjeta completamente vacía.
ALTER TABLE notes.study_flashcards
    DROP CONSTRAINT IF EXISTS study_flashcards_content_check;
ALTER TABLE notes.study_flashcards
    ADD CONSTRAINT study_flashcards_content_check CHECK (
        char_length(btrim(front_content)) > 0
        OR char_length(btrim(back_content)) > 0
        OR front_image_file_id IS NOT NULL
        OR back_image_file_id IS NOT NULL
    );

-- Sesiones de foco completadas o abandonadas. started_at/ended_at son del
-- cliente para que el resumen respete la zona horaria del estudiante.
CREATE TABLE IF NOT EXISTS notes.study_sessions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    subject_id uuid,
    timer_name varchar(120) NOT NULL DEFAULT 'Sesión de estudio',
    focus_minutes int NOT NULL CHECK (focus_minutes BETWEEN 1 AND 720),
    break_minutes int NOT NULL DEFAULT 0 CHECK (break_minutes BETWEEN 0 AND 180),
    started_at timestamptz NOT NULL,
    ended_at timestamptz,
    completed_focus_seconds int NOT NULL DEFAULT 0 CHECK (completed_focus_seconds >= 0),
    completed_breaks int NOT NULL DEFAULT 0 CHECK (completed_breaks >= 0),
    status varchar(20) NOT NULL DEFAULT 'completed'
        CHECK (status IN ('completed', 'abandoned')),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_study_sessions_user_started
    ON notes.study_sessions (user_id, started_at DESC);

COMMIT;
