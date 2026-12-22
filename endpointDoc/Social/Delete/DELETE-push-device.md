# DELETE /push/device

Da de baja el celular del usuario para que no reciba más push (microservicio `social`).

## Req
- Método: `DELETE`, ruta: `/push/device` (protegida con JWT `Bearer`; `back/social/internal/handler/http/push.go`).
- Headers: `Content-Type: application/json`, `Authorization: Bearer <access_token>`.
- Body: `{"token":"<token FCM>"}`, con las mismas reglas que `PUT /push/device`.

## Res
- `204`: dado de baja. También si el token no existía o es de otra cuenta; en ese caso no se borra nada.
- `400`: token inválido. `401`: sin token de sesión. `503`: base no disponible.

## Flujo
- `PushRepository.Remove` borra solo si coinciden usuario y token. Los push pendientes del dispositivo se eliminan en cascada.
- Funciona aunque FCM esté sin configurar.

## Front
- `PushMessaging.unregister` (`front/lib/core/services/push_messaging.dart`), al desactivar los avisos o cerrar sesión. También invalida el token en Firebase.

## Tests
- `internal/handler/http/push_test.go`: `TestPushDevice_Validacion`, `TestPushPG_RegistroYBaja`.
