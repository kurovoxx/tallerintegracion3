-- Preferencias de notificación académicas por usuario (5_4_4).
-- (Antes 005_notification_settings.sql: renumerada porque Development usa
-- 005_calendar_events.sql. Mismo contenido, idempotente: re-aplicarla sobre
-- una base que ya tenía la versión 005 no cambia nada.)
-- evaluation_email_reminders: recibir por correo el resumen de evaluaciones
-- del día siguiente. Sin fila = valores por defecto (activado), así que no
-- hace falta backfill: solo se escribe cuando el usuario cambia algo.
-- user_id es referencia lógica a identity.users.id (sin FK física, como el
-- resto del schema academic). Idempotente.
CREATE TABLE IF NOT EXISTS academic.notification_settings (
    user_id uuid PRIMARY KEY,
    evaluation_email_reminders boolean NOT NULL DEFAULT true,
    updated_at timestamptz NOT NULL DEFAULT now()
);
