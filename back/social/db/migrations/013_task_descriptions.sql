-- Descripción opcional de las tareas (hoja de sprint y tablero Kanban).
-- Se persiste en el backend para que Sprint y Kanban compartan la misma
-- descripción; las tareas antiguas quedan con NULL (compatibles).
-- Idempotente: se aplica sobre volúmenes existentes y bases nuevas.
BEGIN;

ALTER TABLE social.sprint_sheet_tasks
    ADD COLUMN IF NOT EXISTS description text;

ALTER TABLE social.todo_tasks
    ADD COLUMN IF NOT EXISTS description text;

COMMIT;
