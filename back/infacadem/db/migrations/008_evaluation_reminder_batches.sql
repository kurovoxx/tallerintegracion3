-- Resúmenes agrupados de recordatorios de evaluaciones (5_4_4). Idempotente.
-- Requiere 007. No modifica la 007: la extiende.
-- (Antes 007_evaluation_reminder_batches.sql; renumerada junto con 006 y 007.)
--
-- Reglas (ver documentation/evaluation-reminders.md):
--   * Ventana diaria de envío [09:00, 22:00) America/Santiago.
--   * Dos corridas por día de envío (send_date): 'main' (primera pasada
--     desde las 09:00: evaluaciones de hoy aún no notificadas + las de
--     mañana) y 'extra' (primera pasada desde las 20:00: evaluaciones de
--     mañana aún no notificadas). Cada corrida ocurre una sola vez
--     (evaluation_reminder_runs), así que un usuario recibe como máximo dos
--     correos por día.
--   * Cada ítem dice si la evaluación es de hoy o de mañana (kind).
--   * Un ítem queda "activo" mientras su entrega está pendiente, en curso o
--     enviada; si la entrega termina skipped/failed (o la evaluación quedó
--     fuera al revalidar), el ítem se desactiva y la evaluación puede volver
--     a planificarse en una corrida posterior. Las filas no se borran.

-- 1. Entregas: día de envío y corrida. evaluation_date queda como columna
--    histórica (una entrega puede incluir evaluaciones de hoy y de mañana).
ALTER TABLE academic.evaluation_reminder_deliveries
    ADD COLUMN IF NOT EXISTS send_date date,
    ADD COLUMN IF NOT EXISTS slot varchar(10)
        CONSTRAINT evaluation_reminder_deliveries_slot_check CHECK (slot IN ('main', 'extra'));

UPDATE academic.evaluation_reminder_deliveries
SET send_date = evaluation_date - 1
WHERE send_date IS NULL;

ALTER TABLE academic.evaluation_reminder_deliveries
    ALTER COLUMN send_date SET NOT NULL,
    ALTER COLUMN evaluation_date DROP NOT NULL;

-- Entregas del esquema anterior (007, sin corrida) que sigan abiertas se cierran: el
-- nuevo worker vuelve a planificar sus evaluaciones dentro de las reglas.
-- Aplicar con los workers detenidos (ver documentación de despliegue).
UPDATE academic.evaluation_reminder_deliveries
SET status = 'skipped', reason = 'superseded', locked_until = NULL, updated_at = now()
WHERE slot IS NULL AND status IN ('pending', 'processing');

-- 2. Ítems: tipo (hoy/mañana) y estado activo.
ALTER TABLE academic.evaluation_reminder_items
    ADD COLUMN IF NOT EXISTS kind varchar(10)
        CONSTRAINT evaluation_reminder_items_kind_check CHECK (kind IN ('today', 'tomorrow')),
    ADD COLUMN IF NOT EXISTS active boolean NOT NULL DEFAULT true;

UPDATE academic.evaluation_reminder_items SET kind = 'tomorrow' WHERE kind IS NULL;

ALTER TABLE academic.evaluation_reminder_items ALTER COLUMN kind SET NOT NULL;

UPDATE academic.evaluation_reminder_items i
SET active = false
FROM academic.evaluation_reminder_deliveries d
WHERE d.id = i.delivery_id AND d.status IN ('skipped', 'failed') AND i.active;

-- La unicidad pasa a cubrir solo los ítems activos: una evaluación nunca
-- está en dos entregas vigentes o enviadas para la misma fecha, pero una
-- omitida puede volver a planificarse.
ALTER TABLE academic.evaluation_reminder_items
    DROP CONSTRAINT IF EXISTS evaluation_reminder_items_grade_date_key;
-- Reaplicable sobre una base que ya pasó la 009: allí la unicidad es por día
-- de envío (ux_evaluation_reminder_items_active_day) y una misma evaluación sí
-- puede repetirse en días distintos, así que este índice ya no se crea (la
-- 009 lo retira de todos modos). Sin ese caso se crea igual que antes: las
-- bases nuevas lo obtienen y luego la 009 lo reemplaza.
DO $$
BEGIN
    IF to_regclass('academic.ux_evaluation_reminder_items_active_day') IS NULL THEN
        CREATE UNIQUE INDEX IF NOT EXISTS ux_evaluation_reminder_items_active
            ON academic.evaluation_reminder_items (grade_id, scheduled_date)
            WHERE active;
    END IF;
END
$$;

-- 3. Una entrega vigente o enviada por usuario, día y corrida.
CREATE UNIQUE INDEX IF NOT EXISTS ux_evaluation_reminder_deliveries_slot
    ON academic.evaluation_reminder_deliveries (user_id, send_date, slot)
    WHERE slot IS NOT NULL AND status IN ('pending', 'processing', 'sent');
-- Para cerrar entregas de días anteriores.
CREATE INDEX IF NOT EXISTS idx_evaluation_reminder_deliveries_send_date
    ON academic.evaluation_reminder_deliveries (send_date)
    WHERE status IN ('pending', 'processing');

-- 4. Corridas ya ejecutadas: cada (día, corrida) se planifica una sola vez,
--    también con varias réplicas (se inserta en la misma transacción que la
--    planificación, bajo pg_advisory_xact_lock).
CREATE TABLE IF NOT EXISTS academic.evaluation_reminder_runs (
    send_date date NOT NULL,
    slot varchar(10) NOT NULL CHECK (slot IN ('main', 'extra')),
    ran_at timestamptz NOT NULL,
    planned int NOT NULL DEFAULT 0,
    PRIMARY KEY (send_date, slot)
);
