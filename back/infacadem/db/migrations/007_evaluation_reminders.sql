-- Recordatorios de evaluaciones por correo (5_4_4). Idempotente.
-- (Antes 006_evaluation_reminders.sql; renumerada junto con 006 y 008.)
--
-- Una "delivery" es un correo resumen para un usuario con sus evaluaciones
-- de un día (evaluation_date), enviado el día anterior desde las 09:00 de
-- America/Santiago. Ciclo de vida:
--   pending    -> lista para enviarse cuando next_attempt_at <= now()
--   processing -> tomada por un worker hasta locked_until (lease). Si el
--                 proceso cae, otra pasada la retoma al vencer el lease.
--   sent       -> el servidor SMTP aceptó el mensaje (estado final)
--   failed     -> rechazo permanente o reintentos agotados (estado final)
--   skipped    -> no corresponde enviar: correo sin verificar, preferencia
--                 desactivada, sin evaluaciones vigentes, usuario
--                 inexistente o fecha ya pasada (estado final; ver reason)
-- attempts se incrementa al tomarla y sirve de fencing token: solo quien la
-- tomó con ese número puede cerrarla.
--
-- SMTP no permite garantizar exactamente un envío: si el proceso cae
-- después de que el servidor aceptó el correo y antes de marcar `sent`, se
-- reenvía una vez al vencer el lease. Message-ID estable por delivery.
CREATE TABLE IF NOT EXISTS academic.evaluation_reminder_deliveries (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    evaluation_date date NOT NULL,
    status varchar(20) NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'processing', 'sent', 'failed', 'skipped')),
    attempts int NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    next_attempt_at timestamptz NOT NULL DEFAULT now(),
    locked_until timestamptz,
    reason varchar(40),
    last_error text,
    sent_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- Solo se buscan las abiertas (pending o processing con lease vencido).
CREATE INDEX IF NOT EXISTS idx_evaluation_reminder_deliveries_open
    ON academic.evaluation_reminder_deliveries (next_attempt_at)
    WHERE status IN ('pending', 'processing');
CREATE INDEX IF NOT EXISTS idx_evaluation_reminder_deliveries_user
    ON academic.evaluation_reminder_deliveries (user_id, evaluation_date);

-- Evaluaciones incluidas en cada resumen. UNIQUE (grade_id, scheduled_date):
-- una evaluación se recuerda a lo más una vez por fecha. Si cambia de fecha,
-- la nueva fecha genera su propio recordatorio; si se elimina, la fila se
-- borra en cascada y el worker la descarta al revalidar.
CREATE TABLE IF NOT EXISTS academic.evaluation_reminder_items (
    delivery_id uuid NOT NULL
        REFERENCES academic.evaluation_reminder_deliveries(id) ON DELETE CASCADE,
    grade_id uuid NOT NULL REFERENCES academic.grades(id) ON DELETE CASCADE,
    scheduled_date date NOT NULL,
    PRIMARY KEY (delivery_id, grade_id),
    CONSTRAINT evaluation_reminder_items_grade_date_key UNIQUE (grade_id, scheduled_date)
);

-- Para planificar: evaluaciones pendientes por fecha.
CREATE INDEX IF NOT EXISTS idx_grades_scheduled_date
    ON academic.grades (scheduled_date)
    WHERE scheduled_date IS NOT NULL;
