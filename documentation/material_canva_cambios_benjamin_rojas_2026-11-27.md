# Material para Canva — cambios a cargo de Benjamín Rojas

**Uso:** copiar el texto visible en las diapositivas y usar las notas como guion oral.  
**Enfoque:** cambios y decisiones implementadas; no es un repaso de cada tarea del backlog.

## Diapositiva 1 — Cambios en Social, permisos e integración

**Texto visible**

### De roles básicos a permisos seguros y configurables

Benjamín Rojas  
Social · grupos · Notes · Identity

**Notas para exponer**

Mi aporte se concentró en cómo Social administra grupos y permisos, cómo Notes comprueba el acceso a esos grupos y cómo mantener la consistencia cuando una persona sale, es expulsada o se elimina su cuenta.

## Diapositiva 2 — Ciclo de vida de grupos con reglas consistentes

**Texto visible**

- Se consolidó el ciclo de crear y consultar grupos, unirse con invitación, cambiar roles, transferir administración, salir, expulsar y banear.
- Regenerar una invitación invalida el token anterior.
- Expulsión permite volver a entrar; baneo bloquea el reingreso.
- Si sale el único administrador, se promueve al miembro más antiguo; el grupo se elimina si queda vacío.
- Las decisiones sensibles se serializan en transacciones para evitar carreras entre baneo, reingreso y cambios administrativos.

**Notas para exponer**

La autorización se comprueba en Social. Las operaciones que cambian permisos del grupo bloquean la fila del grupo antes de validar la acción; eso cierra la ventana donde un miembro podría reingresar mientras se confirma un baneo o donde un antiguo administrador regeneraría una invitación después de perder su rol.

## Diapositiva 3 — Evolución del modelo de permisos

**Texto visible**

### De “solo admin” a delegación controlada

- Los administradores siempre conservan todos los permisos.
- Por defecto, los miembros no pueden compartir apuntes, agendar reuniones ni editar Sprint/Kanban.
- El administrador puede conceder cada permiso a una persona o habilitarlo para todo el grupo.
- Una denegación individual prevalece sobre el permiso general del grupo.

`Permiso efectivo = (concesión individual O permiso del grupo) Y NO denegación individual`

**Notas para exponer**

La primera política deja las acciones en manos de administradores. La evolución permite delegar trabajo sin hacer miembros administradores. El permiso predeterminado sigue cerrado. El backend calcula y aplica el permiso efectivo; ocultar o mostrar botones en Flutter no es la barrera de seguridad.

## Diapositiva 4 — Social, Notes e Identity trabajan con límites claros

**Texto visible**

- Social expone por gRPC la membresía, el rol y operaciones internas de limpieza.
- Notes consulta a Social antes de permitir compartir un apunte con un grupo.
- Las llamadas internas requieren la clave de servicio; el cliente no puede decidir su propio `user_id` o rol.
- Al salir, ser expulsado o baneado, se inicia la limpieza de accesos relacionados en Notes/Drive y Stream.
- El E2E verifica el flujo entre servidores reales y PostgreSQL, usando proveedores externos simulados.

**Notas para exponer**

Social escucha gRPC en el puerto `9083` dentro de Docker/Kubernetes. La clave interna protege las llamadas de servicio a servicio. La operación principal no se revierte por una falla de Calendar, Discord, Drive o Stream; la limpieza de Stream al salir es best-effort y no tiene reintento automático. Para el borrado de cuenta sí queda estado durable para continuar el proceso.

## Diapositiva 5 — Cambios de datos y verificación

**Texto visible**

| Cambio | Resultado |
|---|---|
| Auth `001_password_resets` | Código de recuperación almacenado como hash, con expiración y máximo de cinco intentos. |
| Social `002`–`003` | Seguimiento durable e idempotente de la limpieza de cuenta y del resultado de la remoción en Stream. |
| Social `006`–`008` | Permisos por miembro, permisos generales del grupo y denegaciones individuales. |
| CI de Social | Suite con PostgreSQL, pruebas gRPC y flujo E2E entre servicios. |

Las migraciones de permisos son aditivas y usan `false` como valor inicial.

**Notas para exponer**

Las migraciones `006`, `007` y `008` agregan, respectivamente, permisos individuales, defaults para todo el grupo y excepciones individuales. No reescriben las membresías existentes: los nuevos permisos permanecen desactivados hasta que un administrador los conceda. El esquema de inicio también incluye los campos. La documentación registra que la CI de Social pasó con la suite completa y PostgreSQL; el E2E entre servicios usa una base de prueba aislada.

## Diapositiva 6 — Aporte de Benjamín a la consolidación MoSCoW

**Texto visible**

### Propuestas para integrar con las reglas del equipo

| Regla | Cambio propuesto | MoSCoW |
|---|---|---|
| `RN-SOCIAL-01` | Agendar reuniones: administrador o miembro con `can_create_meetings` efectivo. | MUST |
| `RN-PROD-02` | Para crear, editar o eliminar Sprint/Kanban: administrador o miembro con `can_edit_kanban` efectivo, además de pertenecer al grupo. | MUST |
| Nueva regla de compartir apuntes | Solo administrador o miembro con `can_share_notes` efectivo puede compartir en el grupo; Notes valida el permiso en backend consultando a Social. | MUST |
| Regla general de permisos | Permiso individual o grupal concede acceso; una denegación individual prevalece; administradores siempre conservan todos los permisos. | MUST |

**Borrador para consolidar con el equipo; pendiente de aprobación e ID definitivo.**

**Notas para exponer**

El catálogo vigente todavía dice que cualquier miembro puede agendar reuniones. Eso no coincide con el comportamiento implementado. Propongo que el equipo integre estas actualizaciones cuando cada integrante entregue sus reglas, como indicó el Scrum Master. La prioridad MUST es una propuesta porque son reglas de autorización; el Scrum Master confirma el texto y la prioridad final.

## Nota de preparación — no copiar a las diapositivas

- El backlog marca la notificación del tiempo restante de Sprint como “En proceso” y la edición de visibilidad de una nota como “Sin empezar”; no presentarlas como cambios terminados.
- Sprint 4 no tiene nombres de tareas ni IDs en las filas de Benjamín, así que no se atribuyen cambios de ese bloque.
- El registro técnico de `documentation/docBenjamin.md` respalda los cambios de Social, gRPC, limpieza, pruebas y decisiones de integridad. El backlog adjunto respalda la atribución de permisos, build de escritorio/móvil y recuperación de contraseña.

## Referencias técnicas para respaldar la presentación

- `documentation/docBenjamin.md`
- `documentation/reglas_negocio.md`
- `back/social/internal/model/group.go`
- `back/social/internal/service/meeting_service.go`
- `back/social/internal/service/sprint_service.go`
- `back/notes/internal/service/note_service.go`
- `back/social/db/migrations/002_account_deletion.sql`
- `back/social/db/migrations/003_account_deletion_stream.sql`
- `back/social/db/migrations/006_member_permissions.sql`
- `back/social/db/migrations/007_group_member_defaults.sql`
- `back/social/db/migrations/008_member_permission_denials.sql`
- `back/auth/db/migrations/001_password_resets.sql`
