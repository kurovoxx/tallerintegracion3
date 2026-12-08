-- 008: historial persistente del tutor de IA sobre apuntes (5_4_3).
--
-- Cada conversación pertenece a UN usuario y a UN apunte; un usuario puede
-- tener varias conversaciones por apunte. Los mensajes se conservan de forma
-- indefinida: solo se borran cuando el usuario elimina la conversación
-- (ON DELETE CASCADE hacia ai_messages) o cuando se elimina el apunte
-- (ON DELETE CASCADE desde notes.notes, igual que adjuntos, likes y shares).
--
-- user_id no tiene FK a identity.users, igual que el resto del esquema notes
-- (notes.notes, note_likes, saved_notes): la vida de los datos por cuenta la
-- gobierna la aplicación (account deletion), no la base.
--
-- Consistencia: Notes inserta la pregunta y la respuesta en la MISMA
-- transacción y solo cuando la IA respondió; nunca queda una pregunta "sin
-- respuesta" guardada. request_id (clave de idempotencia del cliente) evita
-- duplicar un intercambio cuando Flutter reintenta.
--
-- Orden cronológico estable: seq (identity) — created_at puede coincidir
-- dentro de una transacción.
--
-- Concurrencia entre réplicas: busy_until/busy_token son un lease por
-- conversación (UPDATE atómico, sin mantener conexiones abiertas durante la
-- llamada a la IA); origin_request_id + índice único impiden crear dos veces
-- la misma conversación con la misma primera pregunta.
--
-- Eliminación de cuenta: AccountDeletionCleanup borra todas las
-- conversaciones del usuario antes de que Auth borre la identidad (no quedan
-- registros huérfanos). Las escrituras del tutor y esa limpieza se
-- serializan con un advisory lock por usuario.

BEGIN;

CREATE TABLE IF NOT EXISTS notes.ai_conversations (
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

-- Historial de un usuario en un apunte, por última actividad.
CREATE INDEX IF NOT EXISTS idx_ai_conversations_user_note_activity
    ON notes.ai_conversations (user_id, note_id, updated_at DESC, id DESC);

CREATE UNIQUE INDEX IF NOT EXISTS ux_ai_conversations_origin_request
    ON notes.ai_conversations (user_id, note_id, origin_request_id)
    WHERE origin_request_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS notes.ai_messages (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    conversation_id uuid NOT NULL REFERENCES notes.ai_conversations(id) ON DELETE CASCADE,
    seq bigint GENERATED ALWAYS AS IDENTITY,
    role varchar(20) NOT NULL CHECK (role IN ('user', 'assistant')),
    content text NOT NULL CHECK (char_length(content) > 0),
    request_id varchar(128),
    created_at timestamptz NOT NULL DEFAULT now()
);

-- Mensajes de una conversación en orden cronológico.
CREATE INDEX IF NOT EXISTS idx_ai_messages_conversation_seq
    ON notes.ai_messages (conversation_id, seq);

-- Idempotencia: un mismo request_id produce a lo sumo una pregunta y una
-- respuesta por conversación.
CREATE UNIQUE INDEX IF NOT EXISTS ux_ai_messages_conversation_request_role
    ON notes.ai_messages (conversation_id, request_id, role)
    WHERE request_id IS NOT NULL;

COMMIT;
