# PUT /push/device

Registra el celular del usuario para recibir push por Firebase Cloud Messaging (microservicio `social`).

## Req
- Método: `PUT`, ruta: `/push/device` (protegida con JWT `Bearer`; `back/social/internal/handler/http/push.go`).
- Headers: `Content-Type: application/json`, `Authorization: Bearer <access_token>`.
- Body: `{"token":"<token FCM>"}`. Entre 20 y 2048 caracteres, solo letras, números y `_ : . -`.

## Res
- `204`: registrado. Repetir la llamada renueva la fecha del registro.
- `400`: token inválido. `401`: sin token de sesión. `503`: FCM sin configurar o base no disponible.

## Flujo
- `RegisterPushRoutes` → `PushRepository.Register` (upsert en `social.push_devices`). Si el token pertenecía a otra cuenta, pasa a la actual.
- Los registros sin renovar por 30 días dejan de recibir push.

## Front
- `PushMessaging.register` (`front/lib/core/services/push_messaging.dart`), al activar los avisos y en cada sincronización; renueva una vez al día. Con `503` la app sigue con avisos locales.

## Tests
- `internal/handler/http/push_test.go`: `TestPushDevice_Validacion`, `TestPushPG_RegistroYBaja`.
- `internal/repository/push_integration_test.go`: cola y triggers.
