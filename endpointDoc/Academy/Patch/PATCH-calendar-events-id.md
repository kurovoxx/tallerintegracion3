# PATCH /calendar-events/:id

## Req
- Método: `PATCH`, ruta protegida `/calendar-events/:id`.
- Headers: `Authorization: Bearer <access_token>`, `Content-Type: application/json`.
- Body parcial con al menos un campo: `title`, `type`, `event_date` o `description`.
- Enviar `description: ""` para borrar la descripción.

## Res
- `200`: evento actualizado.
- `400`: body, UUID o campos inválidos; `401`: token ausente o inválido; `404`: inexistente o ajeno.

## Propiedad
- La actualización se filtra por ID y por el `user_id` del JWT.
