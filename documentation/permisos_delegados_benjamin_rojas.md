# Permisos delegados en grupos

**Responsable:** Benjamín Rojas  
**Tareas relacionadas:** `4_3_2`, `4_3_3`, `4_3_4`, `4_3_11` y `4_3_12` del backlog de Sprint 3.  
**Alcance:** autorización para compartir apuntes, crear reuniones y modificar Sprint/Kanban mediante permisos individuales o habilitados para el grupo.

## Resumen

El trabajo amplía la política inicial de “solo administradores” con tres permisos que un administrador puede delegar a un miembro o habilitar para todo el grupo. La autorización se valida en los servicios backend; los switches de Flutter sirven para configurar la política, pero no son la barrera de seguridad.

Los administradores conservan acceso completo. Los permisos para miembros y los valores generales del grupo parten desactivados, así que nadie recibe acceso adicional por defecto.

## Modelo de permisos

Los permisos configurables son:

| Acción | Campo |
|---|---|
| Compartir apuntes con el grupo | `can_share_notes` |
| Crear reuniones | `can_create_meetings` |
| Crear, editar o eliminar contenido de Sprint/Kanban | `can_edit_kanban` |

Cada capacidad puede concederse a una persona o habilitarse para todos los miembros. Un administrador también puede excluir a una persona de un permiso habilitado para el grupo.

Para un miembro común, el permiso efectivo se calcula así:

```text
permiso efectivo = (concesión individual OR permiso general del grupo)
                   AND NOT denegación individual
```

Los administradores tienen los tres permisos por su rol, independientemente de los campos de permisos. La delegación no convierte a un miembro en administrador.

## Flujo en la interfaz

### Delegación individual

Desde **Miembros**, un administrador abre el diálogo de permisos de una persona y puede configurar las tres acciones. La interfaz muestra el estado efectivo actual. Si el permiso está heredado del grupo, lo indica y permite excluir a esa persona sin deshabilitarlo para el resto.

Flutter envía únicamente los campos que cambiaron a `PATCH /groups/:id/members/:user_id/permissions`. La operación no permite que el administrador modifique sus propios permisos ni que asigne permisos delegables a otro administrador.

### Permiso para todo el grupo

El componente `GroupPermissionSwitch` permite a un administrador habilitar o retirar cada permiso para los miembros del grupo. Aparece solo después de confirmar el rol de administrador y cargar el estado vigente. Los switches comparten el estado dentro de la aplicación; si el `PATCH` falla, Flutter revierte el cambio visual y muestra el error.

Los switches están integrados en las vistas de apuntes, creación de reuniones y Sprint/Kanban. A los miembros comunes no se les muestra este control.

## Aplicación de la autorización

| Operación | Validación backend |
|---|---|
| Compartir un apunte | Notes valida la propiedad de la nota y la membresía. Si la persona no es administradora, consulta a Social por su permiso efectivo `can_share_notes`; si no está autorizada, rechaza la operación. |
| Crear una reunión | Social verifica la membresía y permite la operación a administradores o miembros con `can_create_meetings` efectivo. La autorización ocurre antes de guardar la reunión y lanzar avisos. |
| Modificar Sprint/Kanban | Social permite escribir a administradores o miembros con `can_edit_kanban` efectivo. La lectura de miembros no se convierte en permiso de escritura. |

Para compartir apuntes, Notes consulta el endpoint interno de Social y recibe el permiso efectivo, incluidos el valor grupal y una posible exclusión individual. Las rutas internas requieren la autenticación servicio-a-servicio configurada para el proyecto.

## API de Social

Las rutas se muestran relativas al servicio Social:

| Método y ruta | Uso y autorización |
|---|---|
| `GET /groups/:id/members` | Lista miembros y sus datos de rol y permisos para la interfaz. Requiere pertenecer al grupo. |
| `PATCH /groups/:id/members/:user_id/permissions` | Cambia parcialmente los permisos efectivos de un miembro común. Solo lo puede usar un administrador. |
| `GET /groups/:id/permissions` | Consulta los permisos habilitados para todo el grupo. Lo puede consultar un miembro del grupo. |
| `PATCH /groups/:id/permissions` | Cambia parcialmente los permisos generales. Solo lo puede usar un administrador. |

Los `PATCH` aceptan uno o más booleanos; los campos omitidos no cambian. Por ejemplo:

```json
{
  "can_create_meetings": true
}
```

En el endpoint por miembro, `false` significa que ese miembro debe quedar sin el permiso efectivo, incluso cuando el grupo lo tenga habilitado. La respuesta contiene el estado resultante.

## Cambios de esquema

Las migraciones son aditivas y mantienen el comportamiento cerrado por defecto:

| Migración | Cambio |
|---|---|
| `006_member_permissions.sql` | Agrega a `social.group_memberships` las concesiones individuales para compartir, reuniones y Kanban. Las tres parten en `false`. |
| `007_group_member_defaults.sql` | Agrega a `social.groups` los permisos generales del grupo. Los tres parten en `false`. |
| `008_member_permission_denials.sql` | Agrega a `social.group_memberships` las exclusiones individuales para que un administrador pueda retirar un permiso heredado del grupo. Parten en `false`. |

Con estos valores iniciales, la migración no concede acceso nuevo a los miembros existentes; los permisos adicionales se habilitan mediante una decisión de administrador.

## Propuesta MoSCoW para revisar con el equipo

Esta tabla resume la intención del cambio. Es una propuesta para consolidar las reglas; no reemplaza la aprobación del Scrum Master ni modifica por sí sola `documentation/reglas_negocio.md`.

| Prioridad | Regla propuesta | Estado |
|---|---|---|
| **MUST** | El backend debe validar membresía y permiso efectivo antes de compartir apuntes, crear reuniones o modificar Sprint/Kanban. | Implementado en Notes y Social. |
| **MUST** | Solo administradores pueden cambiar permisos individuales o generales; el permiso individual denegado prevalece sobre el valor grupal. | Implementado. |
| **MUST** | Los permisos adicionales de miembros deben permanecer desactivados por defecto; el rol administrador conserva acceso completo. | Implementado por modelo y migraciones. |
| **SHOULD** | Alinear `RN-SOCIAL-01` con la política de creación de reuniones que aplica el código. | Pendiente de resolución del equipo; ver nota siguiente. |
| **COULD** | Incorporar un historial visible de quién cambió una delegación y cuándo. | Mejora futura; no forma parte de estas tareas. |
| **WON'T** | Crear roles personalizados adicionales fuera de `admin` y `member` dentro de este cambio. | Fuera del alcance documentado para esta implementación. |

### Regla de negocio pendiente de alinear

`documentation/reglas_negocio.md`, `RN-SOCIAL-01`, todavía indica que cualquier miembro válido puede agendar una reunión. El código actual exige que sea administrador o tenga `can_create_meetings` efectivo. El equipo debe decidir y actualizar la regla para que coincida con el comportamiento deseado; este documento no cambia el catálogo oficial.

## Cobertura de pruebas existente

El repositorio contiene pruebas relacionadas con estas políticas en:

- `back/social/internal/service/admin_policy_test.go`
- `back/social/internal/handler/http/sprint_admin_policy_test.go`
- `back/notes/internal/service/share_admin_policy_test.go`
- `back/social/test/cross_service_e2e_test.go` (`TestCrossService_GroupAdminPolicyWithNotes`)

Esta documentación no ejecutó esas pruebas. Para el estado de las ejecuciones registradas, consultar el historial técnico del sprint y CI.

## Referencias de implementación

- Flutter: `front/lib/features/groups/group_members_tab.dart`, `front/lib/features/groups/group_permission_switch.dart` y `front/lib/core/services/social_service.dart`.
- Modelo Flutter: `front/lib/core/models/social_models.dart`.
- Social: `back/social/internal/service/group_service.go`, `back/social/internal/service/meeting_service.go` y `back/social/internal/service/sprint_service.go`.
- Persistencia de permisos: `back/social/internal/repository/group_repository.go` y `back/social/internal/model/group.go`.
- Notes: `back/notes/internal/service/note_service.go` y `back/notes/internal/service/social_adapter.go`.
- Migraciones: `back/social/db/migrations/006_member_permissions.sql`, `007_group_member_defaults.sql` y `008_member_permission_denials.sql`.
- Registro de tareas: `documentation/registro_ultimo_sprint_benjamin_rojas.md`.
