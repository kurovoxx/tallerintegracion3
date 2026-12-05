# GET /notification-settings/me

## Req
- Método: `GET`, ruta: `/notification-settings/me` (protegida, `back/infacadem/cmd/server/main.go`).
- Headers: `Authorization: Bearer <access_token>`. Sin body ni query. El usuario sale siempre del token.

## Res
- `200`:
  ```json
  {"evaluation_email_reminders": true}
  ```
  - `evaluation_email_reminders`: recibir por correo los resúmenes de evaluaciones (5_4_4): el principal desde las 09:00 de Chile (evaluaciones de mañana y, como "hoy", las de hoy aún no notificadas) y, como máximo, uno adicional desde las 20:00; nada desde las 22:00. Si el usuario nunca lo cambió no hay fila en `academic.notification_settings` y vale `true`. Ver `documentation/evaluation-reminders.md`.
- `401`: `{"error":{"code":"unauthorized|invalid_token|token_expired","message":"..."}}`.
- `503`: `{"error":{"code":"db_unconfigured",...}}` si el servicio arrancó sin BD.
- `500`: `{"error":{"code":"internal_error",...}}` ante fallas de BD.

## Invocación (Front / Otros Servicios)
- **Frontend Flutter:** pendiente (interruptor en el perfil, fuera de este commit).
- **Otros Microservicios:** ninguno. El worker de recordatorios lee la tabla directamente dentro de infacadem.

## Flujo
- `notification_settings_handler.go` (`Get`) → `notification_settings_service.go` (`Get`, valida UUID) → `notification_settings_repository.go` (`Get`: sin fila devuelve los valores por defecto).

## Tests
- `back/infacadem/internal/handler/http/notification_settings_handler_test.go`.
- `back/infacadem/internal/repository/notification_settings_repository_test.go` (opt-in con `ACADEMIC_TEST_DATABASE_URL`, aplica la migración `006` real).
