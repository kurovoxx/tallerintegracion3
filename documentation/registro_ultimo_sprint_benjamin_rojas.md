# Registro técnico del sprint — Benjamín Rojas

**Periodo revisado:** 2–29 de noviembre de 2026.  
**Fecha de revisión:** 30 de noviembre de 2026.  
**Corte del código:** rama `Development`, último commit disponible `48de396` (27 de noviembre de 2026).  
**Fuente de planificación:** `Taller de Integración 3 Backlog  (4).xlsx`, hoja `Sprint3`, bloque de Benjamín, filas 34–47.

## Criterio de revisión

La hoja `Sprint3` es la más reciente por fechas: 2–29 de noviembre. La pestaña `Sprint4` del mismo archivo contiene fechas de 11 de agosto a 2 de septiembre; por lo tanto, su nombre no representa el período más nuevo. Este registro usa las fechas y el bloque de Benjamín de `Sprint3`.

El Excel se usa como evidencia de asignación, estado y estimación. El contenido técnico se contrasta con el historial y el código de `Development`. Los textos del backlog se tratan como datos del proyecto, no como instrucciones que modifiquen la solicitud.

## Estado del backlog

La fila resumen de Benjamín indica **9 horas asignadas, 0 usadas y 9 restantes**. En las filas de tarea hay **10 en `Listo`, 1 en `En proceso` y 2 en `Sin empezar`**. Las fórmulas cacheadas de horas usadas valen cero para todas las filas, incluso las marcadas como listas; el registro de tiempo no permite validar el esfuerzo real.

| Fila | ID | Tarea | Estado | Asignadas | Usadas |
|---:|---|---|---|---:|---:|
| 35 | `4_3_1` | Build `.exe` Windows (CI + instalador) | Listo | 1 h | 0 h |
| 36 | `4_3_2` | Política solo-admins para compartir apuntes en grupo | Listo | 0,5 h | 0 h |
| 37 | `4_3_3` | Política solo-admins para agendar reuniones | Listo | 0,5 h | 0 h |
| 38 | `4_3_4` | Política solo-admins para modificar Sprint/Kanban | Listo | 0,5 h | 0 h |
| 39 | `4_3_5` | Notificación de tiempo restante del Sprint | En proceso | 1 h | 0 h |
| 40 | `4_3_6` | Tests Social: permisos, edición y notificación | Listo | 1 h | 0 h |
| 41 | `4_3_7` | E2E de grupos/permisos con Notes | Listo | 1 h | 0 h |
| 42 | `4_3_9` | Sin título en el backlog | Sin empezar | 0 h | 0 h |
| 43 | `4_3_10` | Crear APK de la aplicación | Listo | 1 h | 0 h |
| 44 | `4_3_11` | Control para delegar permiso de compartir apuntes desde Miembros | Listo | 1 h | 0 h |
| 45 | `4_3_12` | Switch para permisos generales del grupo | Listo | 0,5 h | 0 h |
| 46 | `4_3_13` | Crear `.exe` de Windows | Listo | 1 h | 0 h |
| 47 | `4_3_14` | Sin título en el backlog | Sin empezar | 0 h | 0 h |

El bloque salta el ID `4_3_8`. Las tareas `4_3_1` y `4_3_13` describen ambas el ejecutable Windows; se documentan como dos filas del backlog que comparten el workflow de build/instalador, no como dos sistemas independientes.

## Trabajo terminado respaldado por código

### 1. Políticas de autorización de grupo — `4_3_2`, `4_3_3`, `4_3_4`

Se agregó autorización en el backend para compartir apuntes, agendar reuniones y editar hojas/tareas de Sprint/Kanban. La aplicación no depende únicamente de ocultar botones: Notes y Social vuelven a validar la membresía, el rol y el permiso efectivo antes de mutar recursos.

- **Compartir apuntes (Notes):** `back/notes/internal/service/note_service.go`, `shareLocked`, valida que la nota pertenezca al solicitante y que este sea miembro del grupo. Si no es administrador, consulta `SharePermissionResolver`; `back/notes/internal/service/social_adapter.go` obtiene el permiso efectivo desde Social. Si no está autorizado, devuelve `403`.
- **Agendar reuniones (Social):** `back/social/internal/service/meeting_service.go`, `CreateMeeting`, consulta el rol y, para miembros comunes, `GetMemberPermissions`. Rechaza con `ErrForbidden` cuando `can_create_meetings` efectivo es falso. La persistencia y notificaciones de la reunión ocurren después de la autorización.
- **Editar Sprint/Kanban (Social):** `back/social/internal/service/sprint_service.go`, `requireAdmin`, permite escritura a administradores o miembros con `can_edit_kanban`; las operaciones de creación/edición/eliminación usan esta guarda. La lectura conserva el acceso de miembros.
- **Cambios de política iniciales:** commits `d0b8411` (Notes), `0c97fd0` (reuniones) y `243d9ed` (Sprint/Kanban), del 9 de noviembre.

### 2. Delegación individual y permisos para todo el grupo — `4_3_11`, `4_3_12`

El requisito inicial de “solo administradores” se amplió a permisos configurables por un administrador. Los tres permisos modelados son `can_share_notes`, `can_create_meetings` y `can_edit_kanban`.

- `back/social/db/migrations/006_member_permissions.sql` agrega los permisos por miembro, inicialmente falsos.
- `007_group_member_defaults.sql` agrega los valores por defecto para todo el grupo, también falsos.
- `008_member_permission_denials.sql` permite excluir a una persona de un permiso concedido al grupo.
- El repositorio calcula el permiso efectivo como **(permiso individual OR permiso grupal) AND NOT denegación individual** (`back/social/internal/repository/group_repository.go`, `getMemberPermissions`). Los administradores conservan acceso completo por rol.
- `GroupService.SetMemberPermissions` exige que el actor sea administrador, rechaza cambios vacíos y protege la autogestión. El repositorio hace la escritura en transacción y devuelve el estado efectivo.
- Las rutas de Social son `PATCH /groups/:id/members/:user_id/permissions` para una persona, y `GET/PATCH /groups/:id/permissions` para consultar o cambiar defaults del grupo. `GET /groups/:id/members` expone los permisos efectivos.
- En Flutter, `front/lib/features/groups/group_members_tab.dart` ofrece el diálogo de permisos por miembro. `front/lib/features/groups/group_permission_switch.dart` muestra switches grupales solo después de confirmar que el usuario es administrador; conserva estado compartido entre pantallas y revierte el valor visual si falla el PATCH. `front/lib/core/services/social_service.dart` serializa las actualizaciones parciales.
- `front/lib/core/models/social_models.dart` modela permisos propios, grupales y exclusiones. `GroupPermissionSwitch` está integrado en las vistas de apuntes, reuniones, Sprint y Kanban para que los administradores cambien los defaults del grupo desde esos módulos; el backend sigue siendo quien autoriza cada operación.
- Commits relevantes: `3e2abd9` (delegación, 18 nov.), `41c06d1` (switches de grupo, 20 nov.), `bced2a9` (mostrar permiso efectivo en Miembros, 20 nov.) y `997bbe7` (exclusión individual, 20 nov.).

### 3. Automatización de build Windows e instalador — `4_3_1`, `4_3_13`

`.github/workflows/build-windows.yml` compila Flutter para Windows en modo release, ejecuta análisis y pruebas dentro del workflow, genera el instalador con Inno Setup y crea un ZIP portable. Si se publica un tag `v*`, ambos artefactos se adjuntan a la Release de GitHub. El workflow acepta `api_origin` y lo traduce a los cuatro `dart-define` de los servicios.

`front/windows/installer/setup.iss` instala los archivos de `build/windows/x64/runner/Release`, crea acceso directo en menú Inicio y permite crear otro en el escritorio; el nombre del instalador incorpora la versión (`TallerIntegracion-Setup-<versión>.exe`). El workflow fue incorporado en `fc1a865` (9 nov.).

### 4. Build Android APK — `4_3_10`

`.github/workflows/build-android.yml` configura Java 17 y Flutter 3.47.4, instala dependencias, ejecuta análisis y pruebas, y llama a `flutter build apk --release`. El artefacto se copia como `SigmaAcademy-<versión>.apk`, se publica como artifact de Actions y se adjunta a Releases con tag `v*`. El origen del backend puede inyectarse mediante `api_origin`; si no se entrega, se usan los defaults de `front/lib/core/services/api_config.dart`.

Los commits asociados son `46ff557` (soporte Android y workflow, 16 nov.) y `631f047` (fijar Flutter 3.47.4 y ajuste de validación de Gradle, 16 nov.).

### 5. Pruebas de autorización e integración — `4_3_6`, `4_3_7`

El código incluye pruebas unitarias y de rutas para las políticas: `back/social/internal/service/admin_policy_test.go` cubre denegación a miembros sin permiso y acceso con permisos delegados; `back/social/internal/handler/http/sprint_admin_policy_test.go` verifica la ruta protegida y el contrato de tiempo restante. `back/notes/internal/service/share_admin_policy_test.go` cubre el rechazo y la autorización de compartir apuntes.

`back/social/test/cross_service_e2e_test.go`, `TestCrossService_GroupAdminPolicyWithNotes`, levanta el flujo cruzado y comprueba que el miembro común y el externo no puedan compartir, que el administrador sí pueda y que reuniones/Sprint rechacen al miembro bajo la política inicial. También consulta el endpoint de tiempo restante con una sesión de miembro. El E2E fue agregado en `3871840`; las pruebas sociales de permisos y tiempo restante, en `14d9b7d` (9 nov.).

Esta revisión documenta los casos de prueba existentes; no ejecuté la suite ni afirmo que los workflows hayan corrido correctamente durante esta revisión.

## Tarea que sigue en proceso — `4_3_5`

Existe implementación parcial de backend para consultar el tiempo de Sprint: `GET /groups/:id/sprint-sheets/remaining` está registrado en `back/social/cmd/server/main.go` y lo atiende `SprintHandler.SprintRemaining` (`back/social/internal/handler/http/sprint_sheets.go`). `SprintService.SprintTimeRemaining` (`back/social/internal/service/sprint_sheets.go`) clasifica cada hoja con fechas como `not_started`, `active` o `ended`, calcula `days_remaining` por día UTC y entrega `notify=true` para un Sprint activo con tres días o menos, incluyendo el mensaje correspondiente.

La tarea sigue `En proceso` en el backlog. La búsqueda del repositorio encuentra el endpoint y el E2E que lo consulta, pero no una llamada desde Flutter a `/sprint-sheets/remaining` ni una integración que transforme esa respuesta en una notificación visible del usuario. Por ello, se reporta como **API/cálculo existente, notificación de producto pendiente de completar o confirmar**, no como entrega terminada.

## Actividad adicional del período visible en commits

Estos cambios tienen autor `pvcdf` en el historial de `Development`, pero el backlog no los vincula de forma inequívoca con un ID de tarea:

- `a0eda18` (20 nov.): ajusta el control de tiempo de operaciones best-effort y pruebas relacionadas con notificaciones/fechas de reuniones.
- `b46b340`, `af3973e` y `ed50512` (23 nov.): mueve la bandeja de notificaciones a la barra superior y ajusta su scrollbar y clave de estado no leído para pruebas.
- `48de396` (27 nov.): corrige estado de notificaciones, añade comprobación de estado en su prueba y actualiza iconos Android, Windows y Linux.

## Diferencias y puntos por conciliar

1. **Pestaña más reciente:** este informe usa `Sprint3` por su rango 2–29 nov. La pestaña `Sprint4` es anterior por fechas (11 ago.–2 sep.); el borrador previo que la describía como último sprint no es correcto.
2. **Horas:** el backlog suma 9 h asignadas y conserva 0 h usadas, aunque marca 10 tareas como listas. Las horas reales requieren corregir el registro en Excel.
3. **Filas sin descripción:** `4_3_9` y `4_3_14` no tienen título y están sin empezar; no se les atribuye código. Falta además el ID `4_3_8` en la secuencia visible.
4. **Trabajo de tiempo restante:** la API está en el código, pero el propio backlog la conserva en proceso y no se halló integración Flutter que presente el aviso.
5. **Regla de negocio de reuniones:** `documentation/reglas_negocio.md`, RN-SOCIAL-01, aún dice que cualquier miembro válido puede agendar. La implementación actual exige admin o permiso efectivo `can_create_meetings`. Conviene alinear la regla documentada con la política vigente del código, o decidir si se modifica la política.

## Referencias principales

- Backlog: hoja `Sprint3`, filas 34–47 (resumen y tareas de Benjamín).
- Autorización: `back/social/internal/service/{group_service,meeting_service,sprint_service}.go`; `back/social/internal/repository/group_repository.go`; `back/notes/internal/service/{note_service,social_adapter}.go`.
- API y persistencia de permisos: `back/social/internal/handler/http/group_handler.go`; `back/social/db/migrations/006_member_permissions.sql`, `007_group_member_defaults.sql`, `008_member_permission_denials.sql`.
- Flutter: `front/lib/features/groups/{group_members_tab,group_permission_switch}.dart`; `front/lib/core/{models/social_models,services/social_service}.dart`.
- Distribución: `.github/workflows/build-windows.yml`, `.github/workflows/build-android.yml`, `front/windows/installer/setup.iss`.
- Pruebas: `back/social/internal/service/admin_policy_test.go`; `back/social/internal/handler/http/sprint_admin_policy_test.go`; `back/notes/internal/service/share_admin_policy_test.go`; `back/social/test/cross_service_e2e_test.go`.
