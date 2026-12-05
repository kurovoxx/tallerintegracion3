# GET /groups/:id/meetings

Ventana "próximas reuniones" del grupo (Social, tarea 3_5_14) y reuniones desde una fecha o dentro de un rango para la vista mensual del horario (5_4_1).

## Req
- Método: `GET`, ruta: `/groups/:id/meetings` (protegida con JWT `Bearer`; solo miembros).
- Path: `id` (uuid del grupo).
- Query opcional, RFC3339 con o sin fracción de segundo (`2026-11-01T00:00:00-03:00`, `2026-11-01T03:00:00.000Z`):

  | Parámetros | Resultado |
  |---|---|
  | ninguno | próximas: `scheduled_at >= now`, sin límite (comportamiento original, 3_5_14) |
  | solo `from` | `scheduled_at >= from`, sin límite superior (lo usa la vista mensual de Development: `listMeetings(from:)` envía `from.toUtc().toIso8601String()`) |
  | `from` y `to` | `from <= scheduled_at < to`, incluidas las pasadas; máximo 62 días |
  | solo `to` | `400 invalid_range` (el rango no tiene inicio) |

## Res
- `200`: `{"data":[{"id":"uuid","group_id":"uuid","title":"...","description":null,"scheduled_at":"RFC3339","created_by":"uuid"}]}` (según la tabla de query; siempre en orden cronológico y sin reuniones sin fecha).
- `400`: `invalid_group_id`; `invalid_from` / `invalid_to` si el valor no es RFC3339; `invalid_range` si viene `to` sin `from`, `from >= to` o el rango supera 62 días (`{"error":"<detalle>","code":"<código>"}`). `401`: `unauthorized`. `403`: `forbidden` (no-miembro). `404`: `group_not_found`. `500`: `internal`.

## Flujo
- `MeetingHandler.ListMeetings` (`parseMeetingQuery`) → `MeetingService.ListUpcomingMeetings` (sin query o solo `from`) o `MeetingService.ListMeetingsInRange` (`from` y `to`). Ambos usan `listMeetingsWhere`: `requireGroup` + `requireMembership`, `ListMeetingsByGroup` (mismo SQL, sin cambios) y filtro en memoria por fecha; ordena por `scheduled_at`.

## Front
- Cliente: `SocialService.listMeetings` (`front/lib/core/services/social_service.dart:763`) existe pero **ninguna pantalla lo llama**. Las próximas reuniones se leen de `GET /groups/:id/workspace` (`meetings.upcoming`) en `_loadUpcoming` (`front/lib/features/workspace/schedule_meeting_screen.dart:125`).
- Si se usara: `data[]` → `MeetingItem` (`id, title, description?, scheduled_at`).

## Tests
- `notification_handler_test.go`: `TestMeetings_List_Unit` (solo futura, forma, 403/401/404).
- `meeting_range_test.go`: `TestMeetings_ListRange_Unit` (rango con reuniones pasadas y límites `[from, to)`, offset de Chile, solo `from` con el formato del front, sin parámetros, validaciones `invalid_from`/`invalid_to`/`invalid_range`, 62 días exactos, 403/401/404 en todos los modos).
- `notification_integration_test.go`: `TestNotifPG_FlowLectura` (1 próxima real).
