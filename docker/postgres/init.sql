-- =====================================================
-- SETUP INICIAL
-- =====================================================
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Si vas a recrear todo desde cero, descomenta esta línea primero:
-- DROP SCHEMA IF EXISTS identity, academic, notes, social, ai CASCADE;

-- =====================================================
-- SCHEMAS (uno por microservicio)
-- =====================================================
CREATE SCHEMA IF NOT EXISTS identity;
CREATE SCHEMA IF NOT EXISTS academic;
CREATE SCHEMA IF NOT EXISTS notes;
CREATE SCHEMA IF NOT EXISTS social;
CREATE SCHEMA IF NOT EXISTS ai;

-- =====================================================
-- IDENTITY SERVICE
-- =====================================================

-- H-05: public_id de 12 caracteres Crockford Base32 (60 bits). El DEFAULT usa
-- el generador con reintento; la UNIQUE y el CHECK son la garantía final.
CREATE OR REPLACE FUNCTION identity.generate_public_id()
RETURNS text
LANGUAGE plpgsql
VOLATILE
AS $$
DECLARE
    alphabet CONSTANT text := '0123456789abcdefghjkmnpqrstvwxyz';
    raw bytea := gen_random_bytes(8);
    value bigint := 0;
    result text := '';
BEGIN
    -- 8 bytes aleatorios = 64 bits; se descartan los 4 bits bajos para usar
    -- exactamente 60 bits (12 símbolos de 5 bits).
    FOR i IN 0..6 LOOP
        value := (value << 8) | get_byte(raw, i);
    END LOOP;
    value := (value << 4) | (get_byte(raw, 7) >> 4);

    FOR i IN 0..11 LOOP
        result := result || substr(
            alphabet,
            (((value >> (55 - i * 5)) & 31) + 1)::int,
            1
        );
    END LOOP;
    RETURN result;
END;
$$;

CREATE OR REPLACE FUNCTION identity.generate_unique_public_id()
RETURNS text
LANGUAGE plpgsql
VOLATILE
AS $$
DECLARE
    candidate text;
BEGIN
    FOR attempt IN 1..10 LOOP
        candidate := identity.generate_public_id();
        IF NOT EXISTS (
            SELECT 1 FROM identity.users WHERE public_id = candidate
        ) THEN
            RETURN candidate;
        END IF;
    END LOOP;
    RAISE EXCEPTION 'no se pudo generar un public_id único tras 10 intentos';
END;
$$;

CREATE TABLE identity.users (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    email varchar(255) NOT NULL UNIQUE,
    password_hash varchar(255) NOT NULL,
    public_id text NOT NULL DEFAULT identity.generate_unique_public_id()
        CONSTRAINT users_public_id_key UNIQUE
        CONSTRAINT users_public_id_format
            CHECK (public_id ~ '^[0-9a-hj-km-np-tv-z]{12}$'),
    email_verified_at timestamptz, -- NULL = correo sin confirmar (migración auth 007)
    -- Rol de plataforma (panel admin) y estado de cuenta (migración auth 010).
    -- Independiente del rol admin de grupos de social.
    platform_role varchar(20) NOT NULL DEFAULT 'user'
        CONSTRAINT users_platform_role_check CHECK (platform_role IN ('user', 'admin')),
    status varchar(20) NOT NULL DEFAULT 'active'
        CONSTRAINT users_status_check CHECK (status IN ('active', 'suspended')),
    suspended_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_users_platform_role
    ON identity.users (platform_role) WHERE platform_role <> 'user';
CREATE INDEX idx_users_status_suspended
    ON identity.users (status) WHERE status <> 'active';

-- Tombstones are not FK-linked to users: completed deletions invalidate old JWTs.
CREATE TABLE identity.account_deletions (
    user_id uuid PRIMARY KEY,
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'complete')),
    last_error text,
    started_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    completed_at timestamptz
);
CREATE INDEX idx_account_deletions_pending
    ON identity.account_deletions (updated_at) WHERE status = 'pending';

CREATE TABLE identity.refresh_tokens (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES identity.users(id) ON DELETE CASCADE,
    token_hash varchar(255) NOT NULL,
    token_fingerprint bytea,
    expires_at timestamptz NOT NULL,
    revoked boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_refresh_tokens_user_id ON identity.refresh_tokens(user_id);
CREATE UNIQUE INDEX idx_refresh_tokens_fingerprint
    ON identity.refresh_tokens(token_fingerprint)
    WHERE token_fingerprint IS NOT NULL;

CREATE TABLE identity.password_resets (
    user_id uuid PRIMARY KEY REFERENCES identity.users(id) ON DELETE CASCADE,
    code_hash varchar(255) NOT NULL,
    expires_at timestamptz NOT NULL,
    requested_at timestamptz NOT NULL DEFAULT now(),
    attempts integer NOT NULL DEFAULT 0 CHECK (attempts BETWEEN 0 AND 5)
);

-- Confirmación de correo: un token pendiente por usuario, solo su SHA-256
-- (ver back/auth/db/migrations/007_email_verification.sql).
CREATE TABLE identity.email_verifications (
    user_id uuid PRIMARY KEY REFERENCES identity.users(id) ON DELETE CASCADE,
    token_hash bytea NOT NULL
        CONSTRAINT email_verifications_token_hash_key UNIQUE
        CONSTRAINT email_verifications_token_hash_len CHECK (octet_length(token_hash) = 32),
    expires_at timestamptz NOT NULL,
    requested_at timestamptz NOT NULL DEFAULT now(),
    window_started_at timestamptz NOT NULL DEFAULT now(),
    sends_in_window integer NOT NULL DEFAULT 1 CHECK (sends_in_window >= 0),
    consumed_at timestamptz
);

-- Control del backfill único (back/auth/db/migrations/008_email_verification_backfill.sql).
-- Una base nueva no tiene cuentas previas: se registra el corte con 0 cuentas
-- para que aplicar 008 después nunca confirme cuentas creadas con esta versión.
CREATE TABLE identity.email_verification_backfill (
    id boolean PRIMARY KEY DEFAULT true
        CONSTRAINT email_verification_backfill_single_row CHECK (id),
    cutoff timestamptz NOT NULL,
    accounts_marked integer NOT NULL CHECK (accounts_marked >= 0),
    applied_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
INSERT INTO identity.email_verification_backfill (cutoff, accounts_marked) VALUES (now(), 0);

CREATE TABLE identity.profiles (
    user_id uuid PRIMARY KEY REFERENCES identity.users(id) ON DELETE CASCADE,
    display_name varchar(100) NOT NULL,
    photo_url text, -- URL remota o data URL de imagen recortada por el cliente
    photo_thumb_url text, -- Miniatura 96x96 generada por el cliente para listados
    phone varchar(30),
    institution varchar(200),
    career varchar(200), -- Carrera del usuario (migración auth 011)
    description text,
    visibility varchar(20) NOT NULL DEFAULT 'public' CHECK (visibility IN ('public', 'private')),
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- Conexiones OAuth a servicios externos (Google Calendar, Google Drive) por usuario
CREATE TABLE identity.oauth_connections (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES identity.users(id) ON DELETE CASCADE,
    provider varchar(30) NOT NULL CHECK (provider IN ('google_calendar', 'google_drive')),
    access_token text NOT NULL,
    refresh_token text,
    expires_at timestamptz,
    external_account_email varchar(255),
    revoked_at timestamptz, -- se marca al detectar un 401/403 de la API del proveedor
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (user_id, provider)
);

-- Relación de "seguir" entre usuarios (ver back/auth/db/migrations/009_user_follows.sql).
CREATE TABLE identity.user_follows (
    follower_id uuid NOT NULL,
    following_id uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT user_follows_pkey PRIMARY KEY (follower_id, following_id),
    CONSTRAINT user_follows_follower_fkey FOREIGN KEY (follower_id)
        REFERENCES identity.users(id) ON DELETE CASCADE,
    CONSTRAINT user_follows_following_fkey FOREIGN KEY (following_id)
        REFERENCES identity.users(id) ON DELETE CASCADE,
    CONSTRAINT user_follows_no_self_check CHECK (follower_id <> following_id)
);

CREATE INDEX idx_user_follows_following ON identity.user_follows(following_id);
CREATE INDEX idx_user_follows_follower ON identity.user_follows(follower_id);

-- =====================================================
-- ACADEMIC SERVICE
-- Nota: user_id es referencia LÓGICA a identity.users.id (sin FK física)
-- =====================================================

CREATE TABLE academic.curricula (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    name varchar(200) NOT NULL,
    semester_count int NOT NULL DEFAULT 8 CHECK (semester_count BETWEEN 1 AND 20),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_curricula_user_id ON academic.curricula(user_id);

CREATE TABLE academic.subjects (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    curriculum_id uuid NOT NULL REFERENCES academic.curricula(id) ON DELETE CASCADE,
    name varchar(200) NOT NULL,
    code varchar(50),
    professor varchar(200),
    room varchar(100),
    semester int,
    credits int,
    total_classes int,
    min_attendance_pct decimal(5,2),
    average_decimal_places smallint NOT NULL DEFAULT 2 CHECK (average_decimal_places BETWEEN 0 AND 2),
    status varchar(20) NOT NULL DEFAULT 'in_progress'
        CHECK (status IN ('in_progress', 'approved', 'failed', 'pending'))
);

CREATE INDEX idx_subjects_curriculum_id ON academic.subjects(curriculum_id);

CREATE TABLE academic.schedules (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    subject_id uuid NOT NULL REFERENCES academic.subjects(id) ON DELETE CASCADE,
    day_of_week int NOT NULL CHECK (day_of_week BETWEEN 0 AND 6),
    start_time time NOT NULL,
    end_time time NOT NULL,
    modality varchar(50),
    room varchar(100),
    CHECK (end_time > start_time)
);

CREATE INDEX idx_schedules_subject_id ON academic.schedules(subject_id);

-- Contenidos (unidades) de una materia para el front (UX-05).
CREATE TABLE academic.contents (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    subject_id uuid NOT NULL REFERENCES academic.subjects(id) ON DELETE CASCADE,
    title varchar(200) NOT NULL,
    body text,
    position int NOT NULL DEFAULT 0,
    done boolean NOT NULL DEFAULT false
);

CREATE INDEX idx_contents_subject_id ON academic.contents(subject_id);

-- Una "grade" sin score todavía = evaluación programada a futuro.
-- parent_grade_id: subnotas (una evaluación compuesta por sub-partes cuyo
-- peso se reparte entre ellas, no contra el total de la materia).
CREATE TABLE academic.grades (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    subject_id uuid NOT NULL REFERENCES academic.subjects(id) ON DELETE CASCADE,
    parent_grade_id uuid REFERENCES academic.grades(id) ON DELETE CASCADE,
    is_final_exam boolean NOT NULL DEFAULT false,
    status varchar(20) NOT NULL DEFAULT 'pending' CHECK (status IN ('graded', 'pending', 'excused', 'missing')),
    name varchar(200) NOT NULL,
    -- Escala interna 10-70 (equivale a 1.0-7.0 con un decimal, sin usar floats)
    score smallint CHECK (score BETWEEN 10 AND 70),
    weight decimal(4,3) NOT NULL,
    scheduled_date date,
    topics text,
    notify_discord boolean NOT NULL DEFAULT false,
    google_calendar_event_id varchar(255),
    pinned boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_grades_subject_id ON academic.grades(subject_id);
CREATE INDEX idx_grades_parent_id ON academic.grades(parent_grade_id);

-- Notas requisito a nivel de la materia del alumno (self-service, sin profesor).
CREATE TABLE academic.grade_requirements (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    subject_id uuid NOT NULL REFERENCES academic.subjects(id) ON DELETE CASCADE,
    source_grade_id uuid REFERENCES academic.grades(id) ON DELETE CASCADE,
    checks_final_average boolean NOT NULL DEFAULT false,
    comparator varchar(2) NOT NULL CHECK (comparator IN ('>', '>=', '<', '<=', '=')),
    threshold_value decimal(5,2) NOT NULL,
    action varchar(20) NOT NULL CHECK (action IN ('force_exam', 'force_fail', 'force_pass')),
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (checks_final_average = true OR source_grade_id IS NOT NULL)
);

CREATE INDEX idx_grade_requirements_subject_id ON academic.grade_requirements(subject_id);

CREATE TABLE academic.absences (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    subject_id uuid NOT NULL REFERENCES academic.subjects(id) ON DELETE CASCADE,
    date date NOT NULL,
    justified boolean NOT NULL DEFAULT false,
    source varchar(20),
    type varchar(50),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_absences_subject_id ON academic.absences(subject_id);

-- Prerrequisitos entre ramos (migración infacadem 010): subject_id requiere
-- haber aprobado required_subject_id. Ambos ramos son de la misma malla (lo
-- valida el service); los ciclos también los rechaza el service.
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

-- Catálogo de nombres canónicos de asignaturas (5_2_3, migración 004).
CREATE TABLE IF NOT EXISTS academic.subject_name_catalog (
    name varchar(200) PRIMARY KEY
);

INSERT INTO academic.subject_name_catalog (name) VALUES
    ('Cálculo I'), ('Cálculo II'), ('Cálculo III'), ('Cálculo Diferencial'),
    ('Cálculo Integral'), ('Cálculo Vectorial'), ('Precálculo'),
    ('Álgebra'), ('Álgebra I'), ('Álgebra II'), ('Álgebra Lineal'),
    ('Ecuaciones Diferenciales'), ('Matemáticas Discretas'),
    ('Matemáticas Generales'), ('Introducción a la Matemática'),
    ('Geometría Analítica'), ('Análisis Numérico'), ('Métodos Numéricos'),
    ('Probabilidad y Estadística'), ('Estadística'), ('Estadística Descriptiva'),
    ('Estadística Inferencial'), ('Investigación de Operaciones'),
    ('Física I'), ('Física II'), ('Física III'), ('Física Mecánica'),
    ('Electricidad y Magnetismo'), ('Ondas y Óptica'), ('Termodinámica'),
    ('Mecánica de Fluidos'), ('Química General'), ('Química Orgánica'),
    ('Bioquímica'), ('Biología Celular'), ('Biología General'),
    ('Introducción a la Programación'), ('Programación'), ('Programación I'),
    ('Programación II'), ('Programación Orientada a Objetos'),
    ('Programación Web'), ('Programación Avanzada'), ('Estructuras de Datos'),
    ('Algoritmos y Estructuras de Datos'), ('Análisis de Algoritmos'),
    ('Bases de Datos'), ('Bases de Datos II'), ('Sistemas Operativos'),
    ('Redes de Computadores'), ('Arquitectura de Computadores'),
    ('Ingeniería de Software'), ('Ingeniería de Requisitos'),
    ('Desarrollo de Aplicaciones Móviles'), ('Desarrollo Web'),
    ('Inteligencia Artificial'), ('Aprendizaje Automático'),
    ('Sistemas Inteligentes'), ('Computación Gráfica'), ('Compiladores'),
    ('Teoría de Grafos'), ('Teoría de la Computación'),
    ('Lenguajes de Programación'), ('Seguridad Informática'),
    ('Sistemas de Información'), ('Gestión de Proyectos'),
    ('Taller de Integración'), ('Proyecto de Título'), ('Práctica Profesional'),
    ('Economía'), ('Microeconomía'), ('Macroeconomía'), ('Contabilidad'),
    ('Contabilidad General'), ('Finanzas'), ('Administración'),
    ('Administración de Empresas'), ('Marketing'), ('Derecho Civil'),
    ('Derecho Constitucional'), ('Introducción al Derecho'),
    ('Anatomía'), ('Fisiología'), ('Psicología General'),
    ('Metodología de la Investigación'), ('Comunicación Oral y Escrita'),
    ('Inglés I'), ('Inglés II'), ('Inglés III'), ('Inglés IV'),
    ('Ética Profesional'), ('Antropología Cristiana'), ('Filosofía'),
    ('Dibujo Técnico'), ('Resistencia de Materiales'), ('Mecánica Racional'),
    ('Circuitos Eléctricos'), ('Electrónica'), ('Sistemas Digitales'),
    ('Señales y Sistemas'), ('Control Automático')
ON CONFLICT (name) DO NOTHING;

-- Eventos personales del calendario (Infacadem, migración 005).
CREATE TABLE IF NOT EXISTS academic.calendar_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    title varchar(200) NOT NULL,
    event_type varchar(24) NOT NULL
        CHECK (event_type IN ('delivery', 'exam', 'reminder', 'other')),
    event_date date NOT NULL,
    description text,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_calendar_events_user_date
    ON academic.calendar_events (user_id, event_date);

-- Preferencias de notificación académicas (5_4_4, migración 006). Sin fila =
-- recordatorios de evaluaciones por correo activados.
CREATE TABLE IF NOT EXISTS academic.notification_settings (
    user_id uuid PRIMARY KEY,
    evaluation_email_reminders boolean NOT NULL DEFAULT true,
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- Recordatorios de evaluaciones por correo (5_4_4, migraciones 007 y 008).
-- Estado final equivalente a aplicar 007 + 008 (mismo orden de columnas).
-- Ver las migraciones y documentation/evaluation-reminders.md.
CREATE TABLE IF NOT EXISTS academic.evaluation_reminder_deliveries (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    evaluation_date date, -- histórica (migración 007); las entregas nuevas usan send_date
    status varchar(20) NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'processing', 'sent', 'failed', 'skipped')),
    attempts int NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    next_attempt_at timestamptz NOT NULL DEFAULT now(),
    locked_until timestamptz,
    reason varchar(40),
    last_error text,
    sent_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    send_date date NOT NULL,
    slot varchar(10)
        CONSTRAINT evaluation_reminder_deliveries_slot_check CHECK (slot IN ('main', 'extra'))
);
CREATE INDEX IF NOT EXISTS idx_evaluation_reminder_deliveries_open
    ON academic.evaluation_reminder_deliveries (next_attempt_at)
    WHERE status IN ('pending', 'processing');
CREATE INDEX IF NOT EXISTS idx_evaluation_reminder_deliveries_user
    ON academic.evaluation_reminder_deliveries (user_id, evaluation_date);
CREATE UNIQUE INDEX IF NOT EXISTS ux_evaluation_reminder_deliveries_slot
    ON academic.evaluation_reminder_deliveries (user_id, send_date, slot)
    WHERE slot IS NOT NULL AND status IN ('pending', 'processing', 'sent');
CREATE INDEX IF NOT EXISTS idx_evaluation_reminder_deliveries_send_date
    ON academic.evaluation_reminder_deliveries (send_date)
    WHERE status IN ('pending', 'processing');

CREATE TABLE IF NOT EXISTS academic.evaluation_reminder_items (
    delivery_id uuid NOT NULL
        REFERENCES academic.evaluation_reminder_deliveries(id) ON DELETE CASCADE,
    grade_id uuid NOT NULL REFERENCES academic.grades(id) ON DELETE CASCADE,
    scheduled_date date NOT NULL,
    kind varchar(10) NOT NULL
        CONSTRAINT evaluation_reminder_items_kind_check CHECK (kind IN ('today', 'tomorrow', 'day_after')),
    active boolean NOT NULL DEFAULT true,
    -- Día del resumen (send_date de la entrega); deduplicación diaria (009).
    send_date date NOT NULL,
    PRIMARY KEY (delivery_id, grade_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_evaluation_reminder_items_active_day
    ON academic.evaluation_reminder_items (grade_id, scheduled_date, send_date)
    WHERE active;
CREATE INDEX IF NOT EXISTS idx_grades_scheduled_date
    ON academic.grades (scheduled_date)
    WHERE scheduled_date IS NOT NULL;

CREATE TABLE IF NOT EXISTS academic.evaluation_reminder_runs (
    send_date date NOT NULL,
    slot varchar(10) NOT NULL CHECK (slot IN ('main', 'extra')),
    ran_at timestamptz NOT NULL,
    planned int NOT NULL DEFAULT 0,
    PRIMARY KEY (send_date, slot)
);


-- =====================================================
-- NOTES SERVICE
-- =====================================================

-- El contenido del apunte vive como archivo Markdown en el Drive del autor,
-- no en Postgres. external_file_id es el ID de ese archivo en Drive; puede
-- ser nulo brevemente entre la creación local (offline-first) y el momento
-- en que la sincronización a Drive se completa.
CREATE TABLE notes.notes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    subject_id uuid,
    title varchar(300) NOT NULL,
    external_file_id varchar(255),
    visibility varchar(20) NOT NULL DEFAULT 'private' CHECK (visibility IN ('public', 'private')),
    likes_count int NOT NULL DEFAULT 0,
    forked_from_note_id uuid REFERENCES notes.notes(id) ON DELETE SET NULL,
    sync_status varchar(30) NOT NULL DEFAULT 'synced',
    -- version implementa el versionado optimista de PATCH: cada Update
    -- condiciona la escritura a la versión leída y la incrementa.
    version bigint NOT NULL DEFAULT 1,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE notes.note_tags (
    note_id uuid NOT NULL REFERENCES notes.notes(id) ON DELETE CASCADE,
    tag varchar(100) NOT NULL CHECK (length(tag) BETWEEN 1 AND 100),
    PRIMARY KEY (note_id, tag)
);

CREATE INDEX idx_note_tags_tag_note
    ON notes.note_tags (tag, note_id);

CREATE INDEX idx_notes_user_id ON notes.notes(user_id);
CREATE INDEX idx_notes_subject_id ON notes.notes(subject_id);
CREATE INDEX idx_notes_visibility ON notes.notes(visibility);
-- Un usuario solo puede tener un clon vivo por apunte origen (ver migración
-- 006). El índice parcial excluye las notas creadas desde cero y los clones
-- cuyo original fue borrado (forked_from_note_id pasa a NULL).
CREATE UNIQUE INDEX uq_notes_user_forked_from
    ON notes.notes(user_id, forked_from_note_id)
    WHERE forked_from_note_id IS NOT NULL;

-- Archivos adjuntos (imágenes, PDF, etc), también alojados en el Drive del
-- autor. is_inline distingue si ya está referenciado dentro del Markdown del
-- apunte (imagen embebida) o si es un adjunto suelto listado aparte.
CREATE TABLE notes.note_attachments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    note_id uuid NOT NULL REFERENCES notes.notes(id) ON DELETE CASCADE,
    external_file_id varchar(255) NOT NULL,
    file_url varchar(500) NOT NULL,
    file_type varchar(50) NOT NULL, -- 'image/png', 'application/pdf', etc.
    file_name varchar(300),
    file_size_bytes int,
    is_inline boolean NOT NULL DEFAULT false,
    -- Adjunto del apunte original del que se copió este archivo (NULL en
    -- adjuntos subidos directamente por el autor). Ver migración 006.
    copied_from_attachment_id uuid,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_note_attachments_note_id ON notes.note_attachments(note_id);
COMMENT ON COLUMN notes.note_attachments.copied_from_attachment_id IS
    'Adjunto del apunte original del que se copió este archivo (solo copias)';
-- Idempotencia del copiado de adjuntos: un reintento reutiliza la fila ya
-- creada para el mismo adjunto origen en el mismo clon.
CREATE UNIQUE INDEX uq_note_attachments_copy_source
    ON notes.note_attachments(note_id, copied_from_attachment_id)
    WHERE copied_from_attachment_id IS NOT NULL;

-- Referencia (no copia): "guardar" un apunte de otro usuario para verlo después.
-- note_id es una referencia LÓGICA (sin FK): si el autor borra el original, el
-- guardado sobrevive y se lista como "no disponible" (is_available = false).
-- Ver back/notes/db/migrations/004_saved_notes_unavailable.sql.
CREATE TABLE notes.saved_notes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL, -- ref lógica a identity.users.id (quien guarda)
    note_id uuid NOT NULL, -- ref lógica a notes.notes.id (puede ya no existir)
    saved_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (user_id, note_id)
);

CREATE INDEX idx_saved_notes_user_id ON notes.saved_notes(user_id);
CREATE INDEX idx_saved_notes_note_id ON notes.saved_notes(note_id);

-- Lápida de apuntes borrados: permite responder 410 "no disponible (eliminado
-- por el autor)" y titular los guardados huérfanos. La llena un trigger.
CREATE TABLE notes.note_tombstones (
    note_id uuid PRIMARY KEY,
    owner_user_id uuid NOT NULL,
    title varchar(300) NOT NULL,
    subject_id uuid,
    visibility varchar(20) NOT NULL,
    deleted_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION notes.record_note_tombstone() RETURNS trigger AS $$
BEGIN
    INSERT INTO notes.note_tombstones (note_id, owner_user_id, title, subject_id, visibility)
    VALUES (OLD.id, OLD.user_id, OLD.title, OLD.subject_id, OLD.visibility)
    ON CONFLICT (note_id) DO UPDATE SET deleted_at = now();
    RETURN OLD;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_notes_record_tombstone
    AFTER DELETE ON notes.notes
    FOR EACH ROW EXECUTE FUNCTION notes.record_note_tombstone();

-- Un like por usuario por apunte; likes_count en notes.notes se actualiza
-- en la misma transacción que el insert/delete aquí
CREATE TABLE notes.note_likes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    note_id uuid NOT NULL REFERENCES notes.notes(id) ON DELETE CASCADE,
    user_id uuid NOT NULL, -- ref lógica a identity.users.id
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (note_id, user_id)
);

CREATE INDEX idx_note_likes_note_id ON notes.note_likes(note_id);

-- is_admin_note: true si quien comparte es admin del grupo al momento de
-- compartir (Staff = admin, ya que el rol teacher se eliminó por completo).
-- access_mode: 'link' = cualquiera con el enlace puede ver el archivo en
-- Drive; 'restricted' = se otorga permiso nominal a cada miembro del grupo
-- por su email (más costoso de mantener, pero acota el acceso al grupo).
-- author_followers_snapshot: conteo de seguidores del autor al momento de
-- compartir, usado solo como criterio de desempate de prestigio.
CREATE TABLE notes.shared_notes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    note_id uuid NOT NULL REFERENCES notes.notes(id) ON DELETE CASCADE,
    group_id uuid NOT NULL,
    is_admin_note boolean NOT NULL DEFAULT false,
    access_mode varchar(20) NOT NULL DEFAULT 'link' CHECK (access_mode IN ('link', 'restricted')),
    author_followers_snapshot int NOT NULL DEFAULT 0,
    permission_sync_status text NOT NULL DEFAULT 'pending',
    shared_at timestamptz NOT NULL DEFAULT now(),
    -- Un vínculo por (nota, grupo): compartir dos veces => 409 already_shared.
    CONSTRAINT shared_notes_note_id_group_id_key UNIQUE (note_id, group_id)
);

-- Enlaces públicos inmutables. Cada fila es una copia congelada del apunte
-- (Markdown + adjuntos embebidos como data URLs) para que el visor estático
-- de Cloudflare Pages no dependa de Drive ni de la sesión del autor. El token
-- es opaco e impredecible; note_id/author_id son referencias lógicas sin FK
-- para que el enlace sobreviva a cambios de visibilidad o al borrado local.
CREATE TABLE notes.public_note_snapshots (
    token text PRIMARY KEY,
    note_id uuid NOT NULL,
    author_id uuid NOT NULL,
    title varchar(300) NOT NULL,
    content text NOT NULL,
    attachments jsonb NOT NULL DEFAULT '[]'::jsonb,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_public_note_snapshots_note_id
    ON notes.public_note_snapshots (note_id);
CREATE INDEX idx_public_note_snapshots_author_id
    ON notes.public_note_snapshots (author_id);

-- Enlaces públicos inmutables de sets de flashcards. Cada fila congela el
-- nombre del set y sus tarjetas (Markdown/LaTeX + imágenes como data URLs)
-- para que el visor estático no dependa de Drive ni del set vivo. set_id y
-- author_id son referencias lógicas sin FK deliberadamente.
CREATE TABLE notes.public_flashcard_snapshots (
    token text PRIMARY KEY,
    set_id uuid NOT NULL,
    author_id uuid NOT NULL,
    title varchar(120) NOT NULL,
    cards jsonb NOT NULL DEFAULT '[]'::jsonb,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_public_flashcard_snapshots_set_id
    ON notes.public_flashcard_snapshots (set_id);
CREATE INDEX idx_public_flashcard_snapshots_author_id
    ON notes.public_flashcard_snapshots (author_id);

-- Tombstones block old JWTs after Notes finishes access cleanup. Note content
-- is intentionally retained pending a product decision about account erasure.
CREATE TABLE notes.account_deletion_users (
    user_id uuid PRIMARY KEY,
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'complete')),
    started_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    completed_at timestamptz
);

-- Note-level cleanup intent survives deletion of the group share rows until
-- Drive confirms the desired ACL after restart/retry.
CREATE TABLE notes.account_deletion_group_notes (
    user_id uuid NOT NULL,
    group_id uuid NOT NULL,
    note_id uuid NOT NULL,
    group_deleted boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, group_id, note_id)
);

CREATE INDEX idx_account_deletion_group_notes_group
    ON notes.account_deletion_group_notes (group_id, user_id);

CREATE INDEX idx_shared_notes_group_id ON notes.shared_notes(group_id);
CREATE INDEX idx_shared_notes_note_id ON notes.shared_notes(note_id);

-- Cubre el filtro de mayor impacto (group_id + admin primero). El resto del
-- orden (likes, seguidores, fecha) se resuelve con un sort en memoria tras el
-- JOIN — no se puede cubrir todo con un solo índice porque likes_count vive
-- en notes.notes, no en esta tabla. A esta escala de datos, es instantáneo.
CREATE INDEX idx_shared_notes_group_priority
    ON notes.shared_notes (group_id, is_admin_note DESC);

-- Keep aligned with back/notes/db/migrations/001_reconciliation_and_idempotency.sql.
-- Logical references survive local deletion for subsequent Drive cleanup.
CREATE TABLE notes.drive_reconciliation_queue (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    operation text NOT NULL,
    note_id uuid,
    attachment_id uuid,
    external_file_id text,
    owner_user_id uuid NOT NULL,
    payload jsonb NOT NULL DEFAULT '{}',
    status text NOT NULL DEFAULT 'pending',
    attempts integer NOT NULL DEFAULT 0,
    next_attempt_at timestamptz NOT NULL DEFAULT now(),
    last_error text,
    created_at timestamptz DEFAULT now(),
    updated_at timestamptz DEFAULT now(),
    completed_at timestamptz
);

CREATE INDEX idx_drive_reconciliation_queue_pending
    ON notes.drive_reconciliation_queue (status, next_attempt_at)
    WHERE status IN ('pending', 'failed');

CREATE TABLE notes.idempotency_keys (
    user_id uuid NOT NULL,
    operation text NOT NULL,
    idempotency_key text NOT NULL,
    resource_id uuid,
    request_hash text NOT NULL,
    status text NOT NULL,
    created_at timestamptz DEFAULT now(),
    expires_at timestamptz NOT NULL,
    UNIQUE (user_id, operation, idempotency_key)
);

CREATE TABLE notes.drive_managed_permissions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    note_id uuid NOT NULL,
    external_file_id text NOT NULL,
    principal_type text NOT NULL,
    principal_key text NOT NULL,
    drive_permission_id text,
    role text NOT NULL,
    sync_status text NOT NULL,
    created_at timestamptz DEFAULT now(),
    updated_at timestamptz DEFAULT now(),
    UNIQUE (note_id, principal_type, principal_key)
);

-- Trazabilidad de archivos por cuenta Google Drive para migración multi-cuenta
-- (A -> B -> C -> A) sin duplicados ni pérdida de shares (migración 007).
CREATE TABLE notes.drive_file_locations (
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

CREATE INDEX idx_drive_file_locations_owner_current
    ON notes.drive_file_locations (owner_user_id, is_current)
    WHERE is_current = true;

CREATE UNIQUE INDEX idx_drive_file_locations_entity_current
    ON notes.drive_file_locations (entity_type, entity_id)
    WHERE is_current = true;

-- Historial persistente del tutor de IA (5_4_3; migración notes 009).
CREATE TABLE notes.ai_conversations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    note_id uuid NOT NULL REFERENCES notes.notes(id) ON DELETE CASCADE,
    title varchar(120) NOT NULL CHECK (char_length(btrim(title)) > 0),
    -- Clave de idempotencia de la primera pregunta (conversación creada con
    -- ella): evita duplicar la conversación ante reintentos entre réplicas.
    origin_request_id varchar(128),
    -- Turno en curso (lease entre réplicas): una pregunta a la vez por
    -- conversación; caduca solo si una réplica muere a mitad de turno.
    busy_until timestamptz,
    busy_token varchar(64),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_ai_conversations_user_note_activity
    ON notes.ai_conversations (user_id, note_id, updated_at DESC, id DESC);

CREATE UNIQUE INDEX ux_ai_conversations_origin_request
    ON notes.ai_conversations (user_id, note_id, origin_request_id)
    WHERE origin_request_id IS NOT NULL;

CREATE TABLE notes.ai_messages (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    conversation_id uuid NOT NULL REFERENCES notes.ai_conversations(id) ON DELETE CASCADE,
    seq bigint GENERATED ALWAYS AS IDENTITY,
    role varchar(20) NOT NULL CHECK (role IN ('user', 'assistant')),
    content text NOT NULL CHECK (char_length(content) > 0),
    request_id varchar(128),
    created_at timestamptz NOT NULL DEFAULT now(),
    -- Estados de los adjuntos usados por una respuesta del tutor (solo
    -- metadatos: etiqueta, nombre, tipo, estado, motivo; nunca contenido).
    -- Migración notes 010.
    attachments jsonb CHECK (attachments IS NULL OR jsonb_typeof(attachments) = 'array')
);

CREATE INDEX idx_ai_messages_conversation_seq
    ON notes.ai_messages (conversation_id, seq);

CREATE UNIQUE INDEX ux_ai_messages_conversation_request_role
    ON notes.ai_messages (conversation_id, request_id, role)
    WHERE request_id IS NOT NULL;

-- Consentimiento para enviar a Google Gemini los adjuntos que lee el Tutor IA
-- (exclusivo del tutor; migración notes 010). Vigente si
-- revoked_at IS NULL y la versión coincide con la del aviso actual. Se borra
-- al eliminar la cuenta.
CREATE TABLE notes.ai_attachment_consents (
    user_id uuid PRIMARY KEY,
    consent_version varchar(32) NOT NULL CHECK (char_length(consent_version) > 0),
    granted_at timestamptz NOT NULL DEFAULT now(),
    revoked_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- Zona de estudio (migración notes 011): temporizadores, sets privados de
-- flashcards con SRS y sesiones de foco. Las imágenes de las tarjetas se
-- suben a Drive con POST /notes/upload; aquí solo se guardan sus IDs.
CREATE TABLE notes.study_settings (
    user_id uuid PRIMARY KEY,
    defaults_seeded_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE notes.study_timer_presets (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    name varchar(120) NOT NULL CHECK (char_length(btrim(name)) > 0),
    focus_minutes int NOT NULL CHECK (focus_minutes BETWEEN 1 AND 720),
    break_minutes int NOT NULL DEFAULT 5 CHECK (break_minutes BETWEEN 0 AND 180),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (user_id, name)
);

CREATE INDEX idx_study_timer_presets_user
    ON notes.study_timer_presets (user_id, created_at);

CREATE TABLE notes.study_flashcard_sets (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    name varchar(120) NOT NULL CHECK (char_length(btrim(name)) > 0),
    subject_id uuid,
    last_studied_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_study_flashcard_sets_user
    ON notes.study_flashcard_sets (user_id, updated_at DESC);
CREATE INDEX idx_study_flashcard_sets_subject
    ON notes.study_flashcard_sets (user_id, subject_id);

CREATE TABLE notes.study_flashcards (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    set_id uuid NOT NULL REFERENCES notes.study_flashcard_sets(id) ON DELETE CASCADE,
    front_content text NOT NULL DEFAULT '',
    back_content text NOT NULL DEFAULT '',
    front_image_file_id varchar(255),
    front_image_url varchar(500),
    back_image_file_id varchar(255),
    back_image_url varchar(500),
    card_type varchar(20) NOT NULL DEFAULT 'standard'
        CHECK (card_type IN ('standard', 'diagram')),
    hotspots jsonb NOT NULL DEFAULT '[]'::jsonb,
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
    updated_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT study_flashcards_content_check CHECK (
        char_length(btrim(front_content)) > 0
        OR char_length(btrim(back_content)) > 0
        OR front_image_file_id IS NOT NULL
        OR back_image_file_id IS NOT NULL
    ),
    CONSTRAINT study_flashcards_hotspots_array_check CHECK (
        jsonb_typeof(hotspots) = 'array'
    ),
    CONSTRAINT study_flashcards_diagram_check CHECK (
        card_type <> 'diagram'
        OR (
            front_image_file_id IS NOT NULL
            AND CASE
                WHEN jsonb_typeof(hotspots) = 'array'
                THEN jsonb_array_length(hotspots) > 0
                ELSE false
            END
        )
    )
);

CREATE INDEX idx_study_flashcards_set_position
    ON notes.study_flashcards (set_id, position, created_at);
CREATE INDEX idx_study_flashcards_due
    ON notes.study_flashcards (set_id, due_at)
    WHERE state <> 'new';

CREATE TABLE notes.study_sessions (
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

CREATE INDEX idx_study_sessions_user_started
    ON notes.study_sessions (user_id, started_at DESC);


-- =====================================================
-- SOCIAL / GROUPS SERVICE
-- =====================================================

-- Sin campo "type": ya no existe distinción study/teacher_class desde que se
-- eliminó por completo el rol administrativo de profesor. Todo grupo es un
-- espacio de colaboración entre pares, gestionado por su(s) admin.
CREATE TABLE social.groups (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name varchar(200) NOT NULL,
    description text,
    photo_url text,
    photo_thumb_url text,
    owner_user_id uuid NOT NULL,
    notes_restricted_to_staff boolean NOT NULL DEFAULT false,
    -- Permisos habilitados para TODOS los miembros (los activa un admin).
    members_can_share_notes boolean NOT NULL DEFAULT false,
    members_can_create_meetings boolean NOT NULL DEFAULT false,
    members_can_edit_kanban boolean NOT NULL DEFAULT false,
    invite_token uuid NOT NULL DEFAULT gen_random_uuid() UNIQUE,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE social.group_memberships (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    user_id uuid NOT NULL,
    role varchar(20) NOT NULL DEFAULT 'member' CHECK (role IN ('admin', 'member')),
    joined_at timestamptz NOT NULL DEFAULT now(),
    -- Permisos delegados por un admin a miembros comunes (admins: siempre todos).
    can_share_notes boolean NOT NULL DEFAULT false,
    can_create_meetings boolean NOT NULL DEFAULT false,
    can_edit_kanban boolean NOT NULL DEFAULT false,
    -- Retiro explícito de un permiso a este miembro aunque el grupo lo tenga
    -- habilitado para todos (el admin puede excluir a alguien en concreto).
    deny_share_notes boolean NOT NULL DEFAULT false,
    deny_create_meetings boolean NOT NULL DEFAULT false,
    deny_edit_kanban boolean NOT NULL DEFAULT false,
    UNIQUE (group_id, user_id)
);

CREATE INDEX idx_group_memberships_user_id ON social.group_memberships(user_id);

-- Soporta la query de sucesión automática de admin al borrar una cuenta
-- (filtra por group_id + role, ordena por joined_at)
CREATE INDEX idx_group_memberships_succession ON social.group_memberships(group_id, role, joined_at);

-- Invitaciones a grupos (ver back/social/db/migrations/009_group_invitations.sql).
CREATE TABLE social.group_invitations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    invited_user_id uuid NOT NULL REFERENCES identity.users(id) ON DELETE CASCADE,
    invited_by_user_id uuid NOT NULL REFERENCES identity.users(id) ON DELETE CASCADE,
    status varchar(20) NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'accepted', 'rejected')),
    created_at timestamptz NOT NULL DEFAULT now(),
    responded_at timestamptz
);

CREATE UNIQUE INDEX group_invitations_unique_pending
    ON social.group_invitations (group_id, invited_user_id)
    WHERE status = 'pending';
CREATE INDEX idx_group_invitations_invited_user_id
    ON social.group_invitations (invited_user_id, status);
CREATE INDEX idx_group_invitations_group_id
    ON social.group_invitations (group_id);
CREATE INDEX idx_group_invitations_invited_by_user_id
    ON social.group_invitations (invited_by_user_id);

-- Integración GitHub App + webhooks (ver back/social/db/migrations/011_github_integration.sql).
CREATE TABLE social.github_install_states (
    state varchar(64) PRIMARY KEY,
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    user_id uuid NOT NULL,
    expires_at timestamptz NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_github_install_states_expires
    ON social.github_install_states (expires_at);

CREATE TABLE social.github_integrations (
    group_id uuid PRIMARY KEY REFERENCES social.groups(id) ON DELETE CASCADE,
    installation_id bigint NOT NULL,
    repo_id bigint,
    repo_full_name varchar(200),
    repo_html_url text,
    default_branch varchar(255),
    connected_by uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_github_integrations_installation
    ON social.github_integrations (installation_id);
CREATE INDEX idx_github_integrations_repo
    ON social.github_integrations (repo_id);

CREATE TABLE social.github_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    delivery_id varchar(100) NOT NULL,
    event_type varchar(50) NOT NULL,
    action varchar(50),
    title text NOT NULL,
    actor varchar(100),
    url text,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT github_events_group_delivery_key UNIQUE (group_id, delivery_id)
);
CREATE INDEX idx_github_events_group_created
    ON social.github_events (group_id, created_at DESC);

-- Durable Social deletion tombstones and per-group retries. These deliberately
-- have no FK to groups; the last-member path deletes the group before Notes' ACL
-- revocations necessarily finish.
CREATE TABLE social.account_deletion_users (
    user_id uuid PRIMARY KEY,
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'complete')),
    started_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    completed_at timestamptz
);
CREATE TABLE social.account_deletion_groups (
    user_id uuid NOT NULL,
    group_id uuid NOT NULL,
    membership_removed boolean NOT NULL DEFAULT false,
    group_deleted boolean NOT NULL DEFAULT false,
    stream_removed boolean NOT NULL DEFAULT false,
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'complete')),
    updated_at timestamptz NOT NULL DEFAULT now(),
    completed_at timestamptz,
    PRIMARY KEY (user_id, group_id)
);
CREATE INDEX idx_account_deletion_groups_pending
    ON social.account_deletion_groups (user_id, group_id) WHERE status = 'pending';

-- Bloquea reingreso aunque el usuario tenga un invite_token/link válido
CREATE TABLE social.banned_users (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    user_id uuid NOT NULL, -- ref lógica a identity.users.id
    banned_by_user_id uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (group_id, user_id)
);

CREATE TABLE social.follows (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    follower_user_id uuid NOT NULL,
    followee_user_id uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (follower_user_id, followee_user_id),
    CHECK (follower_user_id <> followee_user_id)
);

CREATE INDEX idx_follows_followee_id ON social.follows(followee_user_id);

-- Contador desnormalizado, mantenido en la misma transacción que insert/delete de follows
CREATE TABLE social.follow_counts (
    user_id uuid PRIMARY KEY, -- ref lógica a identity.users.id
    followers_count int NOT NULL DEFAULT 0,
    following_count int NOT NULL DEFAULT 0
);

-- Config de Discord por grupo: sirve tanto de "chat" (invite_url) como
-- para notificaciones de reuniones/evaluaciones (webhook_url).
-- category_id / channel_id quedan nulos mientras se use el modelo MVP
-- (servidor creado manualmente por el usuario); se usarían si más adelante
-- se automatiza con un bot administrando categorías dentro de un servidor
-- compartido (ver conversación: límite de la API de Discord para crear
-- servidores nuevos por bot).
CREATE TABLE social.discord_integrations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    server_name varchar(200),
    invite_url varchar(500),
    webhook_url varchar(500),
    category_id varchar(50),
    channel_id varchar(50),
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (group_id)
);

-- Canal de chat en Stream (getstream.io) por grupo, creado automáticamente
-- al crear el grupo. El backend emite tokens de conexión por usuario al
-- vuelo con su API secret — no se guardan credenciales de Stream por usuario,
-- solo el identificador del canal.
CREATE TABLE social.stream_channels (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    channel_id varchar(255) NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (group_id)
);

CREATE TABLE social.meetings (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    title varchar(300) NOT NULL,
    description text,
    link varchar(1000),
    scheduled_at timestamptz NOT NULL,
    created_by_user_id uuid NOT NULL,
    notify_discord boolean NOT NULL DEFAULT true,
    google_calendar_event_id varchar(255),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_meetings_group_id ON social.meetings(group_id);

-- To-do list simple (Kanban: Pendiente / En Progreso / Completada)
CREATE TABLE social.todo_boards (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    name varchar(200) NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_todo_boards_group_id ON social.todo_boards(group_id);

CREATE TABLE social.todo_tasks (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    board_id uuid NOT NULL REFERENCES social.todo_boards(id) ON DELETE CASCADE,
    title varchar(300) NOT NULL,
    status varchar(20) NOT NULL DEFAULT 'todo' CHECK (status IN ('todo', 'in_progress', 'done')),
    assignee_user_id uuid,
    due_date date,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    description text
);

CREATE INDEX idx_todo_tasks_board_id ON social.todo_tasks(board_id);

-- Hoja de sprint elaborada: prioridad, estado, horas estimadas vs. usadas por día
CREATE TABLE social.sprint_sheets (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid NOT NULL REFERENCES social.groups(id) ON DELETE CASCADE,
    name varchar(200) NOT NULL,
    period_start date,
    period_end date,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_sprint_sheets_group_id ON social.sprint_sheets(group_id);

CREATE TABLE social.sprint_sheet_tasks (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    sheet_id uuid NOT NULL REFERENCES social.sprint_sheets(id) ON DELETE CASCADE,
    assignee_user_id uuid NOT NULL,
    title varchar(300) NOT NULL,
    priority varchar(10) NOT NULL DEFAULT 'media' CHECK (priority IN ('alta', 'media', 'baja')),
    status varchar(20) NOT NULL DEFAULT 'sin_empezar'
        CHECK (status IN ('sin_empezar', 'pendiente', 'en_proceso', 'listo')),
    estimated_hours decimal(5,2) NOT NULL DEFAULT 0,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    description text
);

CREATE INDEX idx_sprint_sheet_tasks_sheet_id ON social.sprint_sheet_tasks(sheet_id);
CREATE INDEX idx_sprint_sheet_tasks_assignee ON social.sprint_sheet_tasks(assignee_user_id);

-- Horas registradas por tarea en una fecha específica del sprint
-- (horas usadas = SUM(hours); horas restantes = estimated_hours - SUM(hours))
CREATE TABLE social.sprint_sheet_daily_hours (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    task_id uuid NOT NULL REFERENCES social.sprint_sheet_tasks(id) ON DELETE CASCADE,
    log_date date NOT NULL,
    hours decimal(4,2) NOT NULL CHECK (hours >= 0),
    UNIQUE (task_id, log_date)
);

CREATE INDEX idx_sprint_sheet_daily_hours_task_id ON social.sprint_sheet_daily_hours(task_id);

-- Notificación in-app de una reunión, dirigida a cada miembro del grupo
-- (excepto quien la creó). Reemplaza el antiguo schema "messaging" genérico:
-- al ser el único caso de uso de notificación in-app del MVP, no se justifica
-- un schema/servicio aparte para una sola tabla con un solo evento disparador.
CREATE TABLE social.meeting_notifications (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    meeting_id uuid NOT NULL REFERENCES social.meetings(id) ON DELETE CASCADE,
    user_id uuid NOT NULL, -- ref lógica a identity.users.id (destinatario)
    read_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_meeting_notifications_user_id ON social.meeting_notifications(user_id);

-- Invitados por email de una reunión (selección del creador en la agenda).
CREATE TABLE social.meeting_attendees (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    meeting_id uuid NOT NULL REFERENCES social.meetings(id) ON DELETE CASCADE,
    email varchar(255) NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (meeting_id, email)
);

-- =====================================================
-- AI ASSISTANT SERVICE
-- =====================================================

CREATE TABLE ai.conversations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_conversations_user_id ON ai.conversations(user_id);

CREATE TABLE ai.messages (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    conversation_id uuid NOT NULL REFERENCES ai.conversations(id) ON DELETE CASCADE,
    role varchar(20) NOT NULL CHECK (role IN ('user', 'assistant')),
    content text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_messages_conversation_id ON ai.messages(conversation_id);

-- =====================================================
-- GRANTS PARA LA DATA API (schemas personalizados)
-- Para Postgres local (docker) creamos los roles de Supabase si no existen,
-- en Supabase ya existen y el DO no hace nada. Así no falla en docker.
-- =====================================================

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN CREATE ROLE anon NOLOGIN; END IF;
END $$;

GRANT USAGE ON SCHEMA identity, academic, notes, social, ai
    TO service_role, authenticated, anon;

GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA identity TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA academic TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA notes TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA social TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA ai TO service_role;

ALTER DEFAULT PRIVILEGES IN SCHEMA identity, academic, notes, social, ai
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO service_role;

-- FCM: un token activo por instalación. La cola se confirma con la notificación.
CREATE TABLE IF NOT EXISTS social.push_devices (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES identity.users(id) ON DELETE CASCADE,
    token text NOT NULL UNIQUE CHECK (octet_length(token) BETWEEN 20 AND 2048),
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS push_devices_user ON social.push_devices(user_id);

CREATE TABLE IF NOT EXISTS social.push_jobs (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    device_id uuid NOT NULL REFERENCES social.push_devices(id) ON DELETE CASCADE,
    notification_id uuid REFERENCES social.meeting_notifications(id) ON DELETE CASCADE,
    invitation_id uuid REFERENCES social.group_invitations(id) ON DELETE CASCADE,
    attempts integer NOT NULL DEFAULT 0,
    due_at timestamptz NOT NULL DEFAULT now(),
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (num_nonnulls(notification_id, invitation_id) = 1)
);
CREATE INDEX IF NOT EXISTS push_jobs_due ON social.push_jobs(due_at);

CREATE OR REPLACE FUNCTION social.enqueue_push() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_TABLE_NAME = 'meeting_notifications' THEN
        INSERT INTO social.push_jobs(device_id, notification_id)
        SELECT id, NEW.id FROM social.push_devices WHERE user_id = NEW.user_id;
    ELSIF NEW.status = 'pending' THEN
        INSERT INTO social.push_jobs(device_id, invitation_id)
        SELECT id, NEW.id FROM social.push_devices WHERE user_id = NEW.invited_user_id;
    END IF;
    RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS push_meeting ON social.meeting_notifications;
CREATE TRIGGER push_meeting AFTER INSERT ON social.meeting_notifications
    FOR EACH ROW EXECUTE FUNCTION social.enqueue_push();
DROP TRIGGER IF EXISTS push_invitation ON social.group_invitations;
CREATE TRIGGER push_invitation AFTER INSERT ON social.group_invitations
    FOR EACH ROW EXECUTE FUNCTION social.enqueue_push();
