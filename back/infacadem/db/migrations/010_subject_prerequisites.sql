-- Prerrequisitos entre ramos: subject_id requiere haber aprobado
-- required_subject_id. Ambos ramos son de la misma malla (lo valida el
-- service); los ciclos tambien los rechaza el service.
CREATE TABLE IF NOT EXISTS academic.subject_prerequisites (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    subject_id uuid NOT NULL
        REFERENCES academic.subjects (id) ON DELETE CASCADE,
    required_subject_id uuid NOT NULL
        REFERENCES academic.subjects (id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT subject_prerequisites_not_self
        CHECK (subject_id <> required_subject_id),
    CONSTRAINT subject_prerequisites_unique
        UNIQUE (subject_id, required_subject_id)
);

CREATE INDEX IF NOT EXISTS idx_subject_prerequisites_required
    ON academic.subject_prerequisites (required_subject_id);
