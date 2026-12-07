# Presentación oficial — Sigma Academy

**Taller de Integración 3**  
**Corte técnico:** rama `Development`, commit `48de396` (27 de noviembre de 2026).  
**Público:** comunidad académica, equipo docente y evaluadores del proyecto.

## Diapositiva 1 — Sigma Academy

### Gestión académica y colaboración estudiantil en una sola plataforma

- Organización personal del avance académico.
- Apuntes digitales y trabajo colaborativo en grupos.
- Aplicación Flutter para web y plataformas instalables.

**Guion:** Sigma Academy conecta las tareas académicas personales con herramientas de colaboración entre estudiantes, manteniendo servicios especializados para identidad, apuntes, vida grupal y datos académicos.

## Diapositiva 2 — Problema y propuesta

- Currícula, asignaturas, notas, evaluaciones, asistencia y horarios en un mismo espacio.
- Apuntes Markdown disponibles para trabajo personal y colaboración.
- Grupos con miembros, invitaciones, reuniones, Sprint, Kanban y notificaciones.
- Perfiles públicos mediante un código compartible, con controles de privacidad.

**Guion:** La propuesta reúne planificación académica y coordinación entre pares, con reglas de acceso verificadas por el backend.

## Diapositiva 3 — Arquitectura de la plataforma

```text
Flutter (web / Android / Windows / Linux)
                │
         Nginx: gateway /api-*
                │ HTTP/REST
   ┌────────────┼────────────┬───────────┐
   Auth       Notes        Social     Academic
      └──────────── PostgreSQL ─────────┘
         gRPC interno + clave de servicio
```

- Cada backend Go es un módulo independiente y mantiene su propio esquema de PostgreSQL.
- HTTP/REST atiende al cliente; gRPC se usa en integraciones internas seleccionadas.
- La identidad de usuario proviene del JWT. Las llamadas internas requieren `X-Internal-Key` o metadata equivalente.

**Guion:** Los límites por servicio mantienen separadas las responsabilidades y reducen dependencias de código entre equipos. Los servicios comparten una instancia de PostgreSQL, pero no sus repositorios ni sus módulos Go.

## Diapositiva 4 — Auth / Identity

- Registro, inicio de sesión, JWT, rotación de refresh tokens y cierre de sesión.
- Recuperación y confirmación de correo con tokens almacenados como hashes, expiración y límites de envío/intentos.
- Perfil, código público y conexiones OAuth para Google Drive y Calendar.
- Eliminación de cuenta con tombstones para que JWT previamente emitidos no recuperen acceso.

**Decisiones destacadas:** huella de refresh token con índice único parcial; compatibilidad acotada para sesiones antiguas; backfill de confirmación con corte explícito para no confirmar cuentas nuevas por accidente.

## Diapositiva 5 — Notes

- Los apuntes se editan como Markdown y su contenido principal vive en el Google Drive del autor.
- PostgreSQL conserva metadatos, permisos de compartición y estados de sincronización.
- Drift mantiene datos locales y búsqueda FTS5 para apoyar el trabajo offline.
- La versión del apunte aplica bloqueo optimista: una edición concurrente no sobrescribe silenciosamente otra.
- Una cola durable permite reconciliar operaciones de Drive luego de fallos o reinicios.

**Decisiones destacadas:** claves de idempotencia para reintentos; estado explícito de convergencia de permisos de Drive; tombstones para que un apunte guardado que el autor borró aparezca como no disponible; procedencia de adjuntos copiados para evitar duplicados.

## Diapositiva 6 — Social

- Administra grupos, membresías, invitaciones, roles, sucesión, Sprint, Kanban, horas y reuniones.
- Integra notificaciones, Google Calendar, Discord y Stream Chat.
- Los permisos delegables cubren compartir apuntes, agendar reuniones y editar Sprint/Kanban.
- Los administradores pueden conceder permisos por persona o a todo el grupo, y excluir a una persona de un permiso grupal.

```text
Permiso efectivo del miembro =
(permiso individual OR permiso del grupo) AND NOT denegación individual
```

**Decisiones destacadas:** autorización aplicada en backend; operaciones sensibles de grupo serializadas con bloqueos transaccionales; estado de eliminación de cuenta persistido para poder reintentar limpiezas externas. La notificación e integraciones que no son parte de la transacción usan comportamiento best-effort cuando corresponde.

## Diapositiva 7 — Academic / Infacadem

- Mantiene currículas, asignaturas, unidades, evaluaciones, requisitos, horarios y asistencias.
- Soporta notas compuestas en árbol y promedios ponderados.
- Usa escala entera interna de notas 10–70 para evitar cálculos centrales basados en coma flotante.
- Permite configurar entre 1 y 20 semestres por currícula; el valor inicial es 8.
- Expone a Notes una consulta gRPC de asignatura que trata una materia ajena igual que una inexistente (`NOT_FOUND`).

**Decisión destacada:** validaciones de escala, estado y rango quedan expresadas en PostgreSQL, además de las reglas de servicio.

## Diapositiva 8 — IA y servicios complementarios

- El servicio `ai` expone generación y conversión de PDF a Markdown, con JWT y límite de conversiones por usuario.
- Puede utilizar Gemini o un proveedor mock en desarrollo; no depende obligatoriamente de PostgreSQL.
- El frontend configura la dirección de IA aparte del gateway de los servicios principales.
- `realtime` permanece como scaffold; el chat de grupos se integra mediante Stream desde Social.

**Guion:** La conversión de documentos amplía el flujo de apuntes. La presentación distingue esa capacidad auxiliar del chat, que hoy se presta mediante el proveedor integrado, y del scaffold de realtime que aún no forma un servicio de producto completo.

## Diapositiva 9 — Evolución de datos y migraciones

| Servicio | Evolución principal del esquema |
|---|---|
| Auth | Recuperación y confirmación de correo, huella de refresh token, tombstones, fotos y códigos públicos de perfil, y relaciones de seguimiento. |
| Notes | Reconciliación e idempotencia de Drive, control optimista de edición, eliminación recuperable, guardados no disponibles, unicidad de comparticiones y procedencia de copias. |
| Social | Invitados y enlaces de reunión, eliminación durable y estado de Stream, fotos de grupo, permisos por miembro/grupo y denegaciones individuales, invitaciones. |
| Academic | Esquema académico inicial, sala en horarios y número configurable de semestres. |

**Decisión destacada:** las migraciones preparan cambios de esquema y compatibilidad de datos; las nuevas concesiones de permisos parten desactivadas. Un gate de CI aplica el esquema base y las migraciones sobre PostgreSQL antes de construir imágenes.

## Diapositiva 10 — Decisiones transversales

- **Separación de responsabilidades:** un servicio dueño de cada dominio y un esquema de base de datos por servicio.
- **Seguridad por defecto:** identidad derivada del JWT y autorización validada en backend; claves dedicadas para tráfico interno.
- **Resiliencia:** idempotencia, estados persistentes de reconciliación y tombstones para poder completar operaciones después de fallos.
- **Consistencia:** bloqueo optimista para edición de apuntes; bloqueos transaccionales en operaciones sensibles de grupos.
- **Eficiencia:** búsqueda local FTS5, miniaturas para listados, índices parciales y una construcción concurrente del índice de refresh tokens.
- **Contratos explícitos:** gRPC/Protobuf en llamadas internas; SQL generado por sqlc en Social y consultas pgx en los otros módulos.

**Guion:** Estas decisiones buscan que el sistema pueda seguir funcionando con conectividad limitada, evitar pérdida silenciosa de cambios y reducir el costo de propagar datos pesados o inconsistentes.

## Diapositiva 11 — Entrega y operación

- GitHub Actions construye imágenes de los servicios y del frontend; el build depende de que pase la validación de migraciones.
- Hay workflows de pruebas para Auth, Social, gRPC y el recorrido cruzado Auth–Notes–Social.
- Se generan artefactos instalables para Android, Windows y Linux.
- Las imágenes se publican en GHCR; el reinicio de deployments en Kubernetes sigue siendo manual.

**Cierre:** Sigma Academy combina herramientas académicas, notas y colaboración en una arquitectura modular, con énfasis en autorización efectiva, consistencia y recuperación ante fallos.

## Anexo técnico — Migraciones versionadas revisadas

Los nombres se mantienen como aparecen en el repositorio. Los cambios resumidos describen el propósito de cada archivo y no sustituyen la guía operacional de despliegue.

### Auth / Identity

- `001_password_resets.sql`: almacena hash del código de recuperación, expiración y máximo de cinco intentos.
- `002_refresh_token_fingerprint.sql`: añade la huella binaria del refresh token; conserva compatibilidad temporal con filas antiguas.
- `003_refresh_token_fingerprint_index.sql`: índice único parcial sobre huellas no nulas, creado concurrentemente para reducir bloqueo de escrituras.
- `004_account_deletion.sql`: guarda el estado de eliminación y tombstones que sobreviven a la fila del usuario.
- `005_profile_photo.sql`: amplía `photo_url` a texto para soportar imágenes recortadas además de URLs.
- `006_profile_photo_thumb.sql`: agrega miniatura para listados sin transportar la imagen completa.
- `006_public_profile_id.sql`: genera y rellena un código público Crockford de 12 caracteres, con unicidad, validación y valor por defecto.
- `007_email_verification.sql`: registra tokens de confirmación como hash, expiración, consumo y límites de envío.
- `008_email_verification_backfill.sql`: marca las cuentas existentes a una hora de corte y guarda el resultado para no repetir el backfill sobre cuentas nuevas.
- `009_user_follows.sql`: añade relaciones de seguimiento, índices por origen/destino y la regla que impide seguirse a uno mismo.

**Nota de numeración:** Auth contiene dos archivos con prefijo `006`; se distinguen por el nombre completo del archivo.

### Notes

- `001_reconciliation_and_idempotency.sql`: crea la cola de reconciliación de Drive, claves de idempotencia y estado de permisos externos; añade unicidad de likes/guardados y normaliza el estado de sincronización.
- `002_note_version_optimistic_lock.sql`: agrega `version` para detectar actualizaciones simultáneas.
- `003_account_deletion.sql`: persiste el progreso de eliminación y los apuntes/grupos cuya limpieza de permisos Drive aún requiere confirmación.
- `004_saved_notes_unavailable.sql`: permite conservar guardados al borrar el original; registra tombstones para responder con estado de no disponible.
- `005_shared_notes_unique_group.sql`: limita a una compartición por apunte/grupo, conserva la más antigua si había duplicados y deja pendiente la reconciliación del ACL.
- `006_copy_integrity_and_attachment_provenance.sql`: impone una copia viva por usuario/apunte origen y registra el adjunto de origen; aborta si detecta duplicados históricos que requieren resolución manual.

### Social

- `001_meeting_attendees.sql`: registra invitados por correo por reunión y evita repetir el mismo correo en el mismo evento.
- `002_account_deletion.sql`: conserva estados de eliminación por usuario y grupo, aun si el grupo deja de existir.
- `003_account_deletion_stream.sql`: guarda la confirmación de remoción en Stream y reabre trabajos cuyo resultado remoto no quedó persistido.
- `004_meeting_link.sql`: añade el enlace de sala a reuniones.
- `005_group_photo.sql`: añade foto y miniatura para grupos.
- `006_member_permissions.sql`: agrega permisos individuales para notas, reuniones y Kanban/Sprint; todos parten en `false`.
- `007_group_member_defaults.sql`: permite habilitar esos permisos para todo el grupo; los valores iniciales son `false`.
- `008_member_permission_denials.sql`: añade excepciones individuales que prevalecen sobre un permiso grupal.
- `009_group_invitations.sql`: persiste invitaciones con estado, claves foráneas y un índice parcial para permitir solo una invitación pendiente por grupo/usuario.

### Academic / Infacadem

- `001_initial_schema.sql`: define currículas, asignaturas, horarios, contenidos, notas jerárquicas, requisitos y asistencias, con índices y restricciones de dominio. `user_id` es una referencia lógica a Identity, sin FK entre esquemas de servicio.
- `002_schedule_room.sql`: añade sala a cada bloque de horario.
- `003_curriculum_semester_count.sql`: agrega número de semestres entre 1 y 20 con valor inicial 8.

### Control de aplicación

`scripts/validate-migrations.sh` aplica `docker/postgres/init.sql` y luego las carpetas de migraciones de Auth, Notes, Social e Infacadem a PostgreSQL 16 en CI. El workflow de imágenes espera ese job antes de construir/publicar imágenes. La validación prepara el gate del build; la actualización de los deployments del clúster se realiza manualmente.

El backend `ai` y el scaffold `realtime` no tienen migraciones versionadas propias en el repositorio revisado.
