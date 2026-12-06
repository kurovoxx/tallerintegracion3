# PATCH /notification-settings/me

## Req
- Método: `PATCH`, ruta: `/notification-settings/me` (protegida, `back/infacadem/cmd/server/main.go`).
- Headers: `Authorization: Bearer <access_token>`, `Content-Type: application/json`.
- Body:
  ```json
  {"evaluation_email_reminders": false}
  ```
  - `evaluation_email_reminders` (bool, obligatorio en esta versión): activa o desactiva el recordatorio por correo de evaluaciones (5_4_4).

## Res
- `200`: estado resultante, mismo formato que `GET /notification-settings/me`.
- `400`: `{"error":{"code":"bad_request","message":"Request inválido|Nada que actualizar"}}` con JSON inválido, tipo no booleano o body sin campos.
- `401`: `{"error":{"code":"unauthorized|invalid_token|token_expired","message":"..."}}`.
- `503`: `{"error":{"code":"db_unconfigured",...}}` si el servicio arrancó sin BD.
- `500`: `{"error":{"code":"internal_error",...}}` ante fallas de BD.

## Invocación (Front / Otros Servicios)
- **Frontend Flutter:** pendiente (interruptor en el perfil, fuera de este commit).
- **Otros Microservicios:** ninguno.

## Flujo
- `notification_settings_handler.go` (`Update`) → `notification_settings_service.go` (`Update`) → `notification_settings_repository.go` (`SetEvaluationEmailReminders`: `INSERT ... ON CONFLICT (user_id) DO UPDATE`, una fila por usuario).
- Desactivar no cancela un correo que ya se está enviando, pero el worker vuelve a leer la preferencia justo antes de cada envío y descarta (skipped/disabled) los resúmenes pendientes de usuarios que la desactivaron. Esas evaluaciones no se pierden: si la preferencia se reactiva, la siguiente corrida permitida (20:00 para las de mañana; 09:00 del día de la evaluación para las de hoy) vuelve a considerarlas.

## Tests
- `back/infacadem/internal/handler/http/notification_settings_handler_test.go`.
- `back/infacadem/internal/repository/notification_settings_repository_test.go`.
