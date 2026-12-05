# DELETE /calendar-events/:id

## Req
- Método: `DELETE`, ruta protegida `/calendar-events/:id`.
- Headers: `Authorization: Bearer <access_token>`.

## Res
- `204`: evento eliminado.
- `400`: UUID inválido; `401`: token ausente o inválido; `404`: inexistente o ajeno.

## Propiedad
- El borrado se filtra por ID y por el `user_id` del JWT.
