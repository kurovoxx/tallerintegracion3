# GET /calendar-events

## Req
- Método: `GET`, ruta protegida `/calendar-events`.
- Headers: `Authorization: Bearer <access_token>`.
- Query opcional: `from=YYYY-MM-DD`; devuelve eventos de la persona autenticada desde esa fecha, inclusive.

## Res
- `200`: `{"items":[{"id":"...","title":"Entrega","type":"delivery","event_date":"2026-10-12","description":null,"created_at":"...","updated_at":"..."}]}`.
- `400`: fecha `from` inválida; `401`: token ausente o inválido.

## Propiedad
- La consulta filtra siempre por el `user_id` del JWT.
- El calendario envía `from` como la fecha local actual para omitir días pasados.
