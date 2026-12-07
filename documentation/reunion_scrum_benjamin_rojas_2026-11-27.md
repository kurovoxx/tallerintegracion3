# Reunión Scrum — Benjamín Rojas

**Preparado:** 27 de noviembre de 2026  
**Fuentes:** `Taller de Integración 3 Backlog (3).xlsx` (Sprint 0–4) y repositorio `Development` en `ed50512`.

## Resumen para presentar

El trabajo evolucionó desde la gestión básica de grupos y roles hacia autorización por permisos efectivos. Los administradores conservan todos los permisos; pueden delegar a miembros la capacidad de compartir apuntes, agendar reuniones o editar Sprint/Kanban, activar esos permisos para todo el grupo y excluir a integrantes específicos. Social aplica las autorizaciones en backend y Notes consulta los permisos de Social. Las migraciones `006`–`008` agregan el modelo de permisos sin borrar ni reescribir datos existentes.

Hay una discrepancia que conviene resolver en la reunión: las reglas vigentes dicen que cualquier miembro puede agendar reuniones, mientras que la implementación actual requiere permiso efectivo. También hay tareas con estado completado y cero horas registradas, una tarea duplicada en Sprint 1 y filas sin nombre ni ID en Sprint 4.

## Tareas asignadas y estado del backlog

- **Sprint 0 — `1_3_1` a `1_3_20`, Listo:** investigación de Go/Gin/gRPC/sqlc; mockups de vistas académicas; consultas iniciales de `identity.users` y `identity.refresh_tokens`; estructura HTTP → Handler → Service → Repository y Docker Compose.
- **Sprint 1 — `2_3_1` a `2_3_23`, Listo:** ciclo de vida de grupos (crear, consultar, unirse, invitaciones, roles, expulsión, baneo, transferencia, salida y sucesión de administrador); pruebas y documentación; recuperación de contraseña/correo; entorno de microservicios y automatización de CI. El backlog también tiene una fila vacía adicional con ID `2_3_20` en estado “Sin empezar”, duplicado del ID usado para el túnel ngrok.
- **Sprint 2 — `3_3_1` a `3_3_14`, Listo:** protos y servidor gRPC de Social, sucesión y limpieza al salir, integración Social↔Notes↔Identity, puertos Docker/Kubernetes, ajustes de grupos, revisión de integridad, CI, documentación e investigación de IA. El registro técnico de Benjamín documenta, entre otros cambios, la protección de operaciones concurrentes, la limpieza de exmiembros en Stream y los escenarios E2E.
- **Sprint 3 — `4_3_1` a `4_3_12`:** build Windows, APK, políticas de permisos, pruebas y UI de permisos figuran como “Listo”; `4_3_5` (notificación del tiempo restante del Sprint) figura “En proceso”; `4_3_9` (editar visibilidad de una nota) figura “Sin empezar”. El backlog muestra 0 horas usadas para todas estas filas, incluso las que están “Listo”.
- **Sprint 4:** el bloque de Benjamín tiene 12 horas asignadas y 8 usadas, pero las filas no contienen nombres de tareas ni IDs. No es posible asociar esos datos con cambios concretos hasta completar el backlog.

Los estados y horas anteriores son los que declara el Excel; el estado “Listo” por sí solo no demuestra que una tarea esté desplegada. En particular, el alcance actual del repositorio indica que las imágenes se construyen y publican desde CI, pero el despliegue en Kubernetes se reinicia manualmente.

## Decisiones de diseño y cambios relevantes

1. **Separación por servicio y autorización interna.** Social mantiene grupos, roles y permisos; Notes mantiene apuntes y consulta a Social para validar membresía y permisos. Las operaciones de usuario usan la identidad del JWT. Las llamadas entre servicios usan autenticación interna; Social ofrece gRPC y endpoints internos protegidos.
2. **Autorización configurable, aplicada en backend.** El rol `admin` siempre habilita compartir apuntes, crear reuniones y editar Kanban/Sprint. Para un miembro, cada permiso efectivo sigue la regla `(permiso individual OR permiso del grupo) AND NOT denegación individual`. Los valores iniciales son `false`; solo un administrador modifica estos controles. La UI permite configurar permisos por miembro y para todo el grupo.
3. **Consistencia ante concurrencia.** Operaciones sensibles de grupos serializan decisiones bajo bloqueo transaccional del grupo; esto evita, por ejemplo, que un reingreso gane una carrera con un baneo. Los resultados ya confirmados durante limpiezas por cuenta se conservan para que los reintentos puedan continuar.
4. **Efectos externos recuperables.** Las operaciones principales de grupo/notas se confirman en la base propia; la sincronización con Drive, Stream, Calendar o Discord puede ejecutarse después. Las fallas externas no deben deshacer la operación principal; se conserva estado para reconciliar o reintentar donde está implementado. La remoción de Stream por salida/expulsión/baneo es best-effort y no tiene reintento; el borrado de cuenta sí conserva estado durable para continuar la limpieza.

## Migraciones de base de datos relacionadas

| Servicio / migración | Cambio y efecto |
|---|---|
| Auth `001_password_resets.sql` | Persistencia de recuperación mediante hash del código, expiración y máximo de cinco intentos. Relacionada con la tarea de recuperación de contraseña `2_3_21`. |
| Auth `002_refresh_token_fingerprint.sql` y `003_refresh_token_fingerprint_index.sql` | Huella/índice para buscar refresh tokens sin depender de almacenar el token en claro; las filas antiguas pueden seguir el camino de compatibilidad hasta rotar o expirar. Relacionadas con las consultas de refresh token `1_3_12`–`1_3_14`. |
| Social `002_account_deletion.sql` y `003_account_deletion_stream.sql` | Estado durable e idempotente de limpieza de cuenta y grupos; registra la limpieza de Stream y permite reabrir trabajos cuyo resultado remoto no se había confirmado. |
| Social `006_member_permissions.sql` | Agrega permisos individuales `can_share_notes`, `can_create_meetings` y `can_edit_kanban`, todos inicialmente `false`. |
| Social `007_group_member_defaults.sql` | Agrega los tres switches de permiso general del grupo, también inicialmente `false`. |
| Social `008_member_permission_denials.sql` | Agrega denegaciones individuales; una denegación explícita prevalece sobre el switch grupal. |

Las migraciones de permisos son aditivas (`ADD COLUMN IF NOT EXISTS`) y el esquema de inicio en `docker/postgres/init.sql` incluye los mismos campos. El proyecto también cuenta con un validador que aplica las migraciones en CI antes del build de imágenes.

## Cambios propuestos al catálogo de reglas de negocio

Estas son propuestas para revisión del Scrum Master; **no están aprobadas ni se han aplicado** a `documentation/reglas_negocio.md`.

- **Actualizar `RN-SOCIAL-01`:** reemplazar “cualquier miembro válido puede agendar una reunión” por “puede agendarla un administrador o un miembro con permiso efectivo `can_create_meetings`”.
- **Precisar `RN-PROD-02`:** conservar la comprobación de pertenencia al grupo y añadir que crear, editar o eliminar contenido de Sprint/Kanban requiere ser administrador o tener `can_edit_kanban` efectivo.
- **Agregar regla de compartir apuntes en grupo:** solo el administrador o un miembro con `can_share_notes` efectivo puede compartir; Notes valida la autorización consultando a Social en backend.
- **Documentar precedencia de permisos:** los permisos de grupo conceden a todos los miembros, una concesión individual también habilita y una denegación individual prevalece. Los administradores mantienen todos los permisos.

**MoSCoW sugerido para este cambio:** **MUST**, porque define autorización y evita accesos no permitidos. Confirmar prioridad y texto con el Scrum Master.

## Plantilla MoSCoW para cambios de reglas

Usar una ficha por cada regla nueva, modificada o retirada. Elegir una sola prioridad MoSCoW por ficha.

### Cambio [ID o consecutivo]

- **Tipo:** nueva / modificar / retirar
- **Regla(s) afectada(s):**
- **Área funcional:**
- **Texto vigente:**
- **Texto propuesto:**
- **Prioridad MoSCoW:** MUST / SHOULD / COULD / WON'T
- **Motivo y valor para el usuario/equipo:**
- **Criterios de aceptación verificables:**
- **Impacto:** frontend / API / permisos / datos / integraciones / documentación
- **Migración o datos existentes:** ninguna / descripción del cambio, despliegue y reversa
- **Dependencias y riesgos conocidos:**
- **Evidencia relacionada:** tarea del backlog, endpoint, código o pruebas
- **Decisión:** pendiente / aprobada / rechazada / aplazada
- **Responsable de aprobar y fecha:**

**Criterio MoSCoW** (alineado con `documentation/reglas_negocio.md`):

- **MUST:** necesario para el flujo principal, la seguridad o la consistencia.
- **SHOULD:** importante, pero el sistema puede operar sin él.
- **COULD:** mejora secundaria que aporta valor.
- **WON'T:** fuera del alcance de la entrega actual; puede retomarse más adelante.

## Decisiones para cerrar en la reunión

1. Aprobar o ajustar el modelo de permisos delegables y su prioridad MUST.
2. Asignar IDs y aprobar la actualización de `RN-SOCIAL-01`, `RN-PROD-02` y la regla nueva de compartir.
3. Completar nombres/IDs de Sprint 4, corregir el ID duplicado `2_3_20` y revisar horas registradas en tareas marcadas “Listo”.

## Referencias revisadas

- `documentation/docBenjamin.md` — tareas Social, seguridad, integración y decisiones técnicas.
- `documentation/reglas_negocio.md` — reglas vigentes y definiciones MoSCoW.
- `back/social/internal/model/group.go`, `back/social/internal/service/meeting_service.go` y `sprint_service.go` — cálculo y aplicación de permisos.
- `back/notes/internal/service/note_service.go` — autorización para compartir apuntes.
- `back/social/db/migrations/002_account_deletion.sql`, `003_account_deletion_stream.sql`, `006_member_permissions.sql`, `007_group_member_defaults.sql`, `008_member_permission_denials.sql`.
- `back/auth/db/migrations/001_password_resets.sql`, `002_refresh_token_fingerprint.sql`, `003_refresh_token_fingerprint_index.sql`.
- `scripts/validate-migrations.sh` y `.github/workflows/build-images.yml` — validación de migraciones en CI.
