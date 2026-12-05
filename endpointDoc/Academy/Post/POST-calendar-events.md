# POST /calendar-events

## Req
- Método: `POST`, ruta protegida `/calendar-events`.
- Headers: `Authorization: Bearer <access_token>`, `Content-Type: application/json`.
- Body: `{"title":"Entrega","type":"delivery","event_date":"2026-10-12","description":"Subir informe"}`.
- Tipos permitidos: `delivery`, `exam`, `reminder`, `other`.

## Res
- `201`: evento personal creado.
- `400`: título, tipo, fecha o descripción inválidos; `401`: token ausente o inválido.

## Propiedad
- El `user_id` se obtiene del JWT, nunca del body.
