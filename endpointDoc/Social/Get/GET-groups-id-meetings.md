# GET /groups/:id/meetings

Ventana "próximas reuniones" del grupo (Social, tarea 3_5_14) y, con `?from=&to=`, reuniones de un rango de fechas para la vista mensual del horario (5_4_1).

## Req
- Método: `GET`, ruta: `/groups/:id/meetings` (protegida con JWT `Bearer`; solo miembros).
- Path: `id` (uuid del grupo).
- Query opcional (5_4_1): `from` y `to` en RFC3339 (`2026-11-01T00:00:00-03:00`), ambos obligatorios si se usa uno. Rango `[from, to)`, máximo 62 días. Sin query el comportamiento es el original.

## Res
- `200`: `{"data":[{"id":"uuid","group_id":"uuid","title":"...","description":null,"scheduled_at":"RFC3339","created_by":"uuid"}]}` (sin query: `scheduled_at >= now`; con rango: `from <= scheduled_at < to`, incluidas las pasadas; siempre en orden cronológico y sin reuniones sin fecha).
- `400`: `invalid_group_id`; `invalid_range` si falta `from` o `to`, alguno no es RFC3339, `from >= to` o el rango supera 62 días (`{"error":"<detalle>","code":"invalid_range"}`). `401`: `unauthorized`. `403`: `forbidden` (no-miembro). `404`: `group_not_found`. `500`: `internal`.

## Flujo
- `MeetingHandler.ListMeetings` (`parseMeetingRange`) → `MeetingService.ListUpcomingMeetings` (sin query) o `MeetingService.ListMeetingsInRange` (con rango). Ambos usan `listMeetingsWhere`: `requireGroup` + `requireMembership`, `ListMeetingsByGroup` (mismo SQL, sin cambios) y filtro en memoria por fecha; ordena por `scheduled_at`.

## Front
- Cliente: `SocialService.listMeetings` (`front/lib/core/services/social_service.dart:763`) existe pero **ninguna pantalla lo llama**. Las próximas reuniones se leen de `GET /groups/:id/workspace` (`meetings.upcoming`) en `_loadUpcoming` (`front/lib/features/workspace/schedule_meeting_screen.dart:125`).
- Si se usara: `data[]` → `MeetingItem` (`id, title, description?, scheduled_at`).

## Tests
- `notification_handler_test.go`: `TestMeetings_List_Unit` (solo futura, forma, 403/401/404).
- `meeting_range_test.go`: `TestMeetings_ListRange_Unit` (mes pasado, límites `[from, to)`, offset de Chile, validaciones `invalid_range`, 403/401/404).
- `notification_integration_test.go`: `TestNotifPG_FlowLectura` (1 próxima real).
