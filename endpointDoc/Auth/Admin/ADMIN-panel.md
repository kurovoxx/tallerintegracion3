# Panel de administración de plataforma (`/admin/*`, servicio auth)

## Rol de plataforma
- Migración `back/auth/db/migrations/010_platform_admin.sql` (también en `docker/postgres/init.sql`):
  `identity.users.platform_role` (`user` | `admin`), `status` (`active` | `suspended`) y `suspended_at`.
- Es **independiente** del rol `admin` de grupos (`social.group_memberships.role`), que no cambia.
- **Admin inicial**: define `PLATFORM_ADMIN_EMAILS=correo1@x.cl,correo2@x.cl` en el entorno de auth. Auth promueve esos correos al arrancar (cuentas ya existentes) y también en cada login exitoso, así una cuenta registrada después del arranque queda como admin en su primer inicio de sesión. Las cuentas suspendidas no se promueven. Para degradar a alguien de forma permanente hay que sacarlo de la variable y además quitarle el rol desde el panel; si sigue en la lista, vuelve a ser admin en su siguiente login. Alternativa manual:
  `UPDATE identity.users SET platform_role = 'admin' WHERE email = 'tu@correo.cl';`
- Sin la migración aplicada, auth arranca igual: `/admin/*` responde `503 admin_unavailable` y nadie es admin.

## JWT
- Los admins reciben el claim `platform_admin: true` (omitido para el resto; no existe claim `role`).
- Es solo una pista para la interfaz: `RequirePlatformAdmin` vuelve a comprobar en la BD en **cada** request, así que un admin degradado o suspendido pierde el acceso al instante aunque su token siga vigente.
- `GET /auth/me` → `{"user_id": "...", "platform_admin": true|false}` (leído desde la BD). El front lo usa para mostrar el acceso al panel.

## Suspensión
- `status = suspended`: Login y Refresh responden `403 account_suspended` (después de validar credenciales, sin revelar si el correo existe) y se revocan todos sus refresh tokens. El access token vigente caduca solo (`ACCESS_TOKEN_EXPIRES_IN`, 15 min por defecto); los demás servicios validan el JWT localmente.
- No se puede suspender a un admin (primero hay que quitarle el rol) ni cambiar el propio rol o estado.

## Endpoints (todos: `Authorization: Bearer`, admin vigente; si no: 401/403 `platform_admin_required`)
| Método | Ruta | Respuesta |
|---|---|---|
| GET | `/admin/overview` | `{users:{total,active,suspended,admins,verified,new_last_7d,new_last_30d}, platform:{curricula,subjects,notes,public_notes,groups}, generated_at}`. Cada métrica de `platform` es `null` si su esquema no está disponible. |
| GET | `/admin/users?q=&role=&status=&limit=&offset=` | `{items:[{id,email,public_id,display_name,institution,platform_role,status,email_verified,suspended_at,created_at}], total, limit, offset}`. `q` busca en email, nombre y public_id; `limit` 1..100 (25 por defecto). |
| PATCH | `/admin/users/:id` | Body `{platform_role?, status?}` → `200` con el usuario. `400 invalid_admin_update`, `404 user_not_found`, `409 admin_self_change`, `409 cannot_suspend_admin`. |
| GET | `/admin/resources/notes?q=` | `{items:[{id,title,author_id,author_email,author_name,author_status,likes_count,created_at}]}`: últimos 50 apuntes públicos. Solo lectura. |
| GET | `/admin/resources/groups?q=` | `{items:[{id,name,owner_id,owner_email,owner_name,members_count,created_at}]}`: últimos 50 grupos. Solo lectura. |

### Por qué las vistas de recursos son de solo lectura
Ramos, apuntes y grupos viven en los esquemas `academic`, `notes` y `social`. Auth solo los **lee** con conteos y listados acotados en la misma Postgres. No escribe fuera de `identity`. Ocultar o borrar un apunte desde auth se saltaría la lógica del servicio notes (archivo en Drive, permisos gestionados, copias), así que la moderación disponible es **suspender al autor**. Moderar contenido directamente requiere un endpoint interno en notes/social (pendiente).

## Código
- `internal/repository/admin_repository.go`, `internal/service/admin_service.go`, `internal/handler/http/admin_handler.go`, `middleware.RequirePlatformAdmin`, `AuthService.SetPlatformAccess`.
- Tests: `internal/service/admin_service_test.go`, `internal/handler/http/admin_handler_test.go`.
- Front: `front/lib/features/admin/` (pestañas Resumen, Usuarios y Recursos), visible en el menú solo si `/auth/me` devuelve `platform_admin: true`.
