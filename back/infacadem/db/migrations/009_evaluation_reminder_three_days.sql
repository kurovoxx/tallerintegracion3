-- Recordatorios de evaluaciones (5_4_4): ventana de tres días y
-- deduplicación diaria.
--
-- Antes (008): una evaluación se notificaba una sola vez por fecha
-- programada (índice único activo por grade_id + scheduled_date) y solo se
-- avisaba hoy y mañana.
--
-- Ahora: cada resumen incluye evaluaciones de hoy, mañana y pasado mañana.
-- Una misma evaluación puede aparecer como máximo una vez por día de envío
-- (send_date, hora de Chile): si salió en el resumen de las 09:00 no se
-- repite a las 20:00, pero al día siguiente puede volver a aparecer.
--
--   1. evaluation_reminder_items.send_date: día del resumen al que pertenece
--      el ítem (el mismo send_date de su entrega). Se rellena desde la
--      entrega para las filas existentes: el historial no cambia de
--      significado ni pierde filas.
--   2. kind admite 'day_after' (pasado mañana; cabe en varchar(10)).
--   3. El índice único de ítems activos pasa a ser por día de envío:
--      (grade_id, scheduled_date, send_date) WHERE active. Sigue siendo la
--      única fuente de verdad de "ya notificada / reservada" y sigue
--      impidiendo duplicados dentro del mismo día entre réplicas.
--
-- Idempotente. Mantener alineado con docker/postgres/init.sql.

BEGIN;

ALTER TABLE academic.evaluation_reminder_items
    ADD COLUMN IF NOT EXISTS send_date date;

UPDATE academic.evaluation_reminder_items i
SET send_date = d.send_date
FROM academic.evaluation_reminder_deliveries d
WHERE d.id = i.delivery_id AND i.send_date IS NULL;

ALTER TABLE academic.evaluation_reminder_items
    ALTER COLUMN send_date SET NOT NULL;

ALTER TABLE academic.evaluation_reminder_items
    DROP CONSTRAINT IF EXISTS evaluation_reminder_items_kind_check;
ALTER TABLE academic.evaluation_reminder_items
    ADD CONSTRAINT evaluation_reminder_items_kind_check
    CHECK (kind IN ('today', 'tomorrow', 'day_after'));

DROP INDEX IF EXISTS academic.ux_evaluation_reminder_items_active;
CREATE UNIQUE INDEX IF NOT EXISTS ux_evaluation_reminder_items_active_day
    ON academic.evaluation_reminder_items (grade_id, scheduled_date, send_date)
    WHERE active;

COMMIT;
