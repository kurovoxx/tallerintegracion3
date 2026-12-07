-- Nuevo estado "pendiente" para las tareas de la hoja de sprint.
-- Idempotente: se aplica sobre volúmenes existentes y sobre init/schema nuevos.
ALTER TABLE social.sprint_sheet_tasks
    DROP CONSTRAINT IF EXISTS sprint_sheet_tasks_status_check;

ALTER TABLE social.sprint_sheet_tasks
    ADD CONSTRAINT sprint_sheet_tasks_status_check
    CHECK (status IN ('sin_empezar', 'pendiente', 'en_proceso', 'listo'));
