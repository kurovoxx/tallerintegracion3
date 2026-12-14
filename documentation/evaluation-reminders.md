# Recordatorios de evaluaciones por correo (5_4_4)

Academic (`back/infacadem`) avisa por correo de las evaluaciones pendientes con **resúmenes agrupados**: como máximo **dos correos por usuario y día**, nunca de noche y sin repetir evaluaciones ya notificadas.

## Reglas de envío (hora de Chile, `America/Santiago`)

| Momento | Qué se envía |
|---|---|
| **09:00 — resumen principal** (`main`) | Un correo por usuario con sus evaluaciones pendientes de **hoy**, **mañana** y **pasado mañana** (ventana de tres días, migración 009), en secciones separadas por fecha. |
| **20:00 — resumen adicional** (`extra`) | Como máximo un segundo correo con las evaluaciones de **mañana** y **pasado mañana** que no salieron en el resumen principal (agregadas o liberadas después de él). Lo agregado entre las 09:00 y las 20:00 **se acumula** aquí; no genera correos inmediatos. |
| **22:00 — corte** | Desde las 22:00 y hasta las 09:00 no se planifica ni se envía nada, tampoco reintentos. |

**Deduplicación diaria (migración 009):** una evaluación aparece como máximo **una vez por día de envío**. Si salió a las 09:00 no se repite a las 20:00, pero al día siguiente puede volver a aparecer; así, una evaluación se recuerda hasta **tres días seguidos** (como "pasado mañana", "mañana" y "hoy"), nunca dos veces el mismo día.

Cada corrida se ejecuta **una sola vez por día**: la primera pasada del worker a partir de esa hora. Si el servicio estuvo caído a las 09:00, el resumen principal sale en la primera pasada al volver, siempre antes de las 22:00. El adicional nunca sale en la misma pasada que el principal.

### Evaluaciones agregadas tarde

| Agregada… | Resultado |
|---|---|
| Antes de las 09:00, para mañana o pasado mañana | Resumen principal (como "Mañana" o "Pasado mañana"). |
| Entre 09:00 y 20:00, para mañana o pasado mañana | Resumen adicional de las 20:00. |
| Después del adicional o desde las 22:00, para mañana (p. ej. 21:59 con el adicional ya enviado, 22:00, 22:01, 23:50) | Nada de noche. Al día siguiente (el de la evaluación) entra en el resumen de las 09:00 en la sección **"Hoy, <fecha>"**. Nunca se anuncia como "mañana". |
| Después de las 09:00, para **hoy** | No se envía: el adicional solo lleva mañana y pasado mañana, y la evaluación es ese mismo día. No hay tercer correo. |

El tipo de cada evaluación dentro del correo es explícito (`kind`: `today` / `tomorrow` / `day_after`) y el asunto refleja el contenido: "mañana tienes N", "hoy tienes N", "pasado mañana tienes N" o, con varias fechas, "tienes N hoy, M mañana y K pasado mañana" (omitiendo las vacías).

### Preferencia y correo verificado

- `academic.notification_settings.evaluation_email_reminders` (por defecto `true`; `GET`/`PATCH /notification-settings/me`). Desactivada: no se planifica ni se envía. Se revisa al planificar y otra vez justo antes de enviar.
- Correo sin verificar (`email_verified = false` en `LookupUsers` de Auth): no se envía (`skipped/email_unverified`).
- **Reconsideración:** una entrega omitida (`skipped`) o fallida (`failed`) **libera** sus evaluaciones sin borrar el historial. Si el usuario reactiva la preferencia o verifica su correo, la siguiente corrida permitida las vuelve a considerar (la de las 20:00 para mañana y pasado mañana, o la de las 09:00 del día siguiente).
- Una evaluación **enviada** no se repite el mismo día; al día siguiente vuelve a considerarse si sigue pendiente y dentro de la ventana. Una evaluación con nota, eliminada o con la fecha cambiada se descarta al revalidar justo antes de enviar; si cambió de fecha, la nueva fecha se recuerda en su momento.

## Diseño

- **Dónde:** el worker vive en Academic, dueño de las evaluaciones, la preferencia y el estado de envío. Auth sigue siendo la fuente del correo y de su verificación (`LookupUsers` por gRPC con `x-internal-key`; campo aditivo `email_verified`).
- **Mailer:** `internal/mail` es una copia del `SMTPMailer` de Auth (Sprint 3), con `Message-ID` estable por entrega. Los servicios no se importan entre sí (AGENTS.md).
- **Fechas:** se calcula todo con fechas civiles `yyyy-MM-dd` en hora de Chile (`civil_date.go`): la fecha de hoy es la fecha local de `now` y los días se suman en UTC. Nunca se construye una medianoche local, porque en el cambio de horario de septiembre (00:00 → 01:00) esa hora no existe y Go la normaliza al día anterior. tzdata va embebido en el binario (`time/tzdata`).

### Tablas

| Tabla | Migración | Propósito |
|---|---|---|
| `academic.notification_settings` | 006 | Preferencia por usuario (sin fila = activada). |
| `academic.evaluation_reminder_deliveries` | 007 + 008 | Un correo resumen: `user_id`, `send_date` (día de envío), `slot` (`main`/`extra`), `status`, `attempts`, `next_attempt_at`, `locked_until`, `reason`, `last_error`, `sent_at`. `evaluation_date` es histórica (migración 007). |
| `academic.evaluation_reminder_items` | 007 + 008 + 009 | Evaluaciones de cada correo: `grade_id`, `scheduled_date`, `kind` (`today`/`tomorrow`/`day_after`), `active`, `send_date` (día del resumen, 009). |
| `academic.evaluation_reminder_runs` | 008 | Corridas ya ejecutadas: `(send_date, slot)`. |

Garantías en la base de datos (no en memoria):

- `ux_evaluation_reminder_items_active_day (grade_id, scheduled_date, send_date) WHERE active` (009; reemplaza a `ux_evaluation_reminder_items_active` de la 008): una evaluación no puede estar en dos entregas vigentes o enviadas del mismo día de envío.
- `ux_evaluation_reminder_deliveries_slot (user_id, send_date, slot) WHERE status IN (pending, processing, sent)`: una entrega vigente o enviada por usuario, día y corrida.
- `evaluation_reminder_runs` se inserta en la misma transacción que la planificación, bajo `pg_advisory_xact_lock`: con varias réplicas, solo una ejecuta cada corrida.

### Estados

```
pending ──claim──▶ processing ──▶ sent      (SMTP aceptó; ítems notificados quedan activos)
   ▲                   │      ──▶ skipped   (no corresponde; libera ítems)
   └──── reintento ────┤      ──▶ failed    (rechazo permanente o 5 intentos; libera ítems)
                       └─ lease vencido (proceso caído) ─▶ otra pasada la retoma
```

`reason`: `email_unverified`, `disabled`, `no_evaluations`, `user_not_found`, `no_email`, `window_closed` (fuera de [09:00, 22:00) o de un día anterior), `max_attempts`, `smtp_rejected`, `superseded` (entregas del esquema anterior, migración 007, cerradas por la migración 008).

### Ciclo de una pasada (`RunOnce`, cada `EVALUATION_REMINDER_INTERVAL`, en cada réplica)

1. **Cerrar entregas de días anteriores** que sigan pendientes (o en curso con lease vencido): `skipped/window_closed`, ítems liberados.
2. Fuera de la ventana [09:00, 22:00): fin de la pasada.
3. **Corrida `main`** si no se ejecutó hoy; **corrida `extra`** desde las 20:00, si la `main` ya se había ejecutado en una pasada anterior y la `extra` no.
4. **Tomar entregas de a una** (`FOR UPDATE SKIP LOCKED`, lease, `attempts + 1`), revalidar (día y ventana, preferencia, evaluaciones vigentes, destinatario en Auth) y enviar. Antes de cada claim se vuelve a mirar la hora real: si ya salió de la ventana (o cambió el día) la pasada no toma más entregas.
5. **Cerrar con fencing:** solo actualiza si la fila sigue en `processing` con el mismo `attempts`, así un worker cuyo lease venció no pisa al que la retomó. El cierre y el ajuste de ítems van en una transacción.

### Reloj y lease

Una pasada puede durar minutos (hasta 50 entregas). Por eso el worker **no** reutiliza la hora del inicio de la pasada en los puntos críticos: usa la hora real del momento (`passClock`) para

- el **lease**: `locked_until = hora real del claim + EVALUATION_REMINDER_LEASE`;
- la **ventana**: antes de tomar cada entrega y otra vez **justo antes de abrir la sesión SMTP**. Si Auth o la BD tardaron y ya son las 22:00, la entrega queda `skipped/window_closed` y sus evaluaciones se liberan;
- los **reintentos**: `next_attempt_at = hora real del fallo + espera`.

**Invariante de seguridad entre réplicas:** el trabajo de una entrega tomada está acotado por un contexto de `lease/2` (Auth 5 s y SMTP 10 s caben de sobra) más el cierre (`Finish`, 10 s). Con el lease mínimo de 1 min eso es ≤ 40 s < 60 s, así que ninguna otra réplica puede retomar una entrega mientras sigue en curso, y no hace falta renovar el lease. Si el proceso muere, la entrega se retoma al vencer el lease y el **fencing por `attempts`** (cada claim lo incrementa: es el token de propiedad) impide que el worker viejo la cierre después. Supuesto: los relojes de las réplicas y de Postgres están sincronizados (NTP) con un desfase menor que `lease/2 − 10 s`.

**Corte de las 22:00:** ninguna sesión SMTP **empieza** a las 22:00 o después (según la hora del worker). Un envío que empezó antes puede terminar algunos segundos después del corte (a lo más `lease/2`, en la práctica el timeout SMTP de 10 s); un mensaje que el servidor ya aceptó no se puede cancelar.

Reintentos: el primero a los 5 min (`EVALUATION_REMINDER_RETRY_DELAY`), luego 10, 20 y 40 (tope 1 h). Al 5.º intento fallido, `failed`. Un reintento que caería después de las 22:00 no se envía: la entrega se cierra al día siguiente (`window_closed`) y sus evaluaciones salen como "hoy" en la `main`.

### Recuperación y apagado ordenado

- **Caída del proceso:** la entrega en `processing` se retoma cuando vence el lease (`EVALUATION_REMINDER_LEASE`, 5 min). Probado con Postgres real y en Docker con dos réplicas.
- **SIGTERM/SIGINT:** el worker deja de tomar entregas. La entrega en curso termina con su propio contexto (acotado a lease/2, sin cancelarse por el apagado) y `main` la espera como máximo `EVALUATION_REMINDER_SHUTDOWN_TIMEOUT` (20 s) antes de apagar HTTP y gRPC. Si el plazo se agota, el proceso sale igual y la entrega se recupera por lease; el fencing impide que el worker viejo la cierre después. En Kubernetes, `terminationGracePeriodSeconds: 40` deja margen para 20 s de worker más 10 s de HTTP/gRPC.

## Límite conocido de SMTP

SMTP no permite garantizar exactamente un envío. Si el proceso cae (o el apagado se agota) **después** de que el servidor aceptó el mensaje y **antes** de registrar `sent`, la entrega se retoma al vencer el lease y el estudiante puede recibir el mismo resumen dos veces. Para mitigarlo, la ventana es corta (timeout SMTP de 10 s, cierre inmediato) y el `Message-ID` es estable por entrega (`evaluation-reminder-<id>@<dominio del remitente>`); algunos clientes lo usan para agrupar duplicados. Si la conexión se corta **antes** de que el servidor acepte (caso probado en Docker), no hay duplicado.

## Configuración (infacadem)

| Variable | Defecto | Uso |
|---|---|---|
| `EVALUATION_REMINDERS_ENABLED` | apagado | **Solo `true` activa el envío real.** Vacío, `false` u otro valor lo dejan apagado. |
| `EVALUATION_REMINDER_SEND_HOUR` | `9` | Resumen principal (hora local). |
| `EVALUATION_REMINDER_SECOND_HOUR` | `20` | Resumen adicional. |
| `EVALUATION_REMINDER_CUTOFF_HOUR` | `22` | Corte: nada desde esta hora. Debe cumplirse 0 < principal < adicional < corte ≤ 24; si no, se usa 9/20/22. |
| `EVALUATION_REMINDER_INTERVAL` | `5m` | Frecuencia de pasadas (1m a 24h). |
| `EVALUATION_REMINDER_LEASE` | `5m` | Tiempo máximo en `processing`, contado desde el claim real, antes de que otra pasada la retome (1m a 1h). El trabajo de una entrega está acotado a la mitad. |
| `EVALUATION_REMINDER_RETRY_DELAY` | `5m` | Espera del primer reintento, luego x2 (1m a 6h). |
| `EVALUATION_REMINDER_SHUTDOWN_TIMEOUT` | `20s` | Espera máxima del envío en curso al apagar (1s a 5m). |
| `IDENTITY_GRPC_ADDR` | `auth:9080` (compose/k8s) | IdentityService. |
| `INTERNAL_API_KEY` | — | `x-internal-key` hacia Auth. |
| `SMTP_HOST`, `SMTP_PORT`, `SMTP_TLS_MODE`, `SMTP_USERNAME`, `SMTP_PASSWORD`, `SMTP_FROM`, `SMTP_FROM_NAME` | `smtp.gmail.com`, `587`, `starttls`, —, —, = usuario, `Sigma Academy` | Los mismos nombres que Auth. |

Al arrancar, el log indica el motivo si el worker no inicia (nombra variables, nunca valores). Si inicia, registra `ENVÍO REAL ACTIVO vía SMTP <host>:<puerto>` y el horario.

### Desarrollo local (seguro por defecto)

- `docker-compose.yml` y `.env.example` dejan `EVALUATION_REMINDERS_ENABLED=false`. Aunque `SMTP_PASSWORD` tenga una credencial real (por ejemplo, para probar la confirmación de correo de Auth), **no se envían recordatorios**.
- Para probar el worker localmente, se recomienda un SMTP de prueba con TLS y `EVALUATION_REMINDERS_ENABLED=true` explícito.
- `scripts/run-local.sh` aplica **todas** las migraciones de `back/infacadem/db/migrations` en orden lexicográfico (`LC_ALL=C`), igual que el gate del CI. Sirve para volúmenes existentes: no borra datos y se puede ejecutar varias veces.

### Kubernetes

- `k8s/manifests.yaml` (infacadem): `EVALUATION_REMINDERS_ENABLED="true"` explícito, `EVALUATION_REMINDER_SHUTDOWN_TIMEOUT=20s`, `IDENTITY_GRPC_ADDR=auth:9080`, `terminationGracePeriodSeconds: 40`. `SMTP_*` e `INTERNAL_API_KEY` llegan por `envFrom: ti3-secrets`, igual que en Auth.
- `k8s/create-secrets.sh` incluye las 7 claves `SMTP_*` con valores de ejemplo (sin credenciales). Para revisar el secreto real sin imprimir valores: `kubectl describe secret ti3-secrets -n student-brojas`. Sin `SMTP_USERNAME`/`SMTP_PASSWORD` en el secreto, el worker no arranca (y Auth tampoco envía sus correos).

## Despliegue

1. Detener los workers de Academic antes de migrar, si ya corría una versión anterior del worker.
2. Aplicar, en orden, sobre bases existentes: `back/infacadem/db/migrations/006_notification_settings.sql`, `007_evaluation_reminders.sql` y `008_evaluation_reminder_batches.sql` y `009_evaluation_reminder_three_days.sql` (la `005` es `005_calendar_events.sql`, de Development). Son idempotentes. `docker/postgres/init.sql` ya trae el estado final para bases nuevas, y `scripts/run-local.sh` aplica todas las de Academic en local.

**Numeración:** hasta la fase de correcciones estas migraciones se llamaban `005_notification_settings`, `006_evaluation_reminders` y `007_evaluation_reminder_batches`. Se renumeraron a 006–008 porque Development agregó `005_calendar_events.sql`. El proyecto no registra migraciones aplicadas en ninguna tabla (se aplican por archivo con `psql` y son idempotentes), así que una base que ya aplicó los nombres antiguos puede aplicar los nuevos sin efectos: el contenido es el mismo.

**Reaplicación de la 008:** la `008` crea el índice único `ux_evaluation_reminder_items_active (grade_id, scheduled_date)`, que la `009` retira y reemplaza por `ux_evaluation_reminder_items_active_day`. En una base que ya pasó la 009 y donde una misma evaluación se repitió en días de envío distintos, ese índice ya no puede crearse (las filas son válidas con el modelo nuevo) y reaplicar el archivo fallaba. Por eso la `008` crea el índice solo si `ux_evaluation_reminder_items_active_day` no existe: el estado final es idéntico y el archivo se puede reaplicar completo desde `scripts/run-local.sh`, el gate de CI o un despliegue manual.
3. Desplegar Auth con el campo `email_verified`. Un Auth anterior lo deja en `false` y Academic no envía a nadie (falla cerrado).
4. Verificar que `ti3-secrets` tenga las claves `SMTP_*`.

## Deuda técnica conocida (fuera de esta tarea)

- **B2:** las cuentas suspendidas (`identity.users.status`) reciben recordatorios; `LookupUsers` no informa el estado.
- **B4:** no hay limpieza periódica de entregas antiguas; quedan entregas sin ítems al borrar una malla.
- **B5:** se recuerdan evaluaciones de ramos ya aprobados o reprobados.
- **B7:** tercera copia del mailer SMTP en el repositorio (Auth, Social, Academic).
- **P1:** seis tests de integración de Academic (`academic_integration_test.go`, `academic_server_test.go`) fallan también en `Development`: su esquema embebido no tiene `semester_count` (migración 003).
- **P2:** el gRPC de Academic (`:9081`) no exige `x-internal-key` y compose lo publica en el host.

## Tests

- `internal/service/evaluation_reminder_behavior_test.go` (Postgres; aplica las migraciones reales): resumen de las 09:00, acumulación en el adicional, agregadas a las 21:59 / 22:00 / 22:01 / 23:50, hoy y mañana juntos, agregada tarde para hoy, reactivación de la preferencia, verificación tardía, réplicas concurrentes, reinicio con entrega pendiente, reintentos que alcanzan el corte, cambio de fecha, eliminación y calificación antes del envío, cambio de horario de septiembre, y una simulación de dos días con pasadas cada 5 min (máximo 2 correos por día, ninguno fuera de la ventana y sin repetir una evaluación el mismo día).
- `internal/service/evaluation_reminder_three_days_test.go` (Postgres): una evaluación avisada tres días seguidos y nunca dos veces el mismo día (pasadas cada 10 min durante cuatro días), lo de las 09:00 no se repite a las 20:00 y lo nuevo sí entra, reintento que no duplica con el adicional, fallida que se libera para el adicional, reinicio sin duplicar, fin del horario de verano de abril; y agrupación de la plantilla en tres secciones (HTML y texto).
- `internal/service/evaluation_reminder_dst_test.go`: fechas civiles en abril y septiembre (2025 a 2027), hora repetida de abril, cambios de mes, de año y bisiesto, y día de envío frente a fecha evaluada.
- `internal/service/evaluation_reminder_clock_test.go` (Postgres, lease de 1 min y reloj simulado): lease contado desde el claim real (otra réplica no retoma una entrega en curso), recuperación al vencer el lease con fencing, réplicas con pasadas largas, corte de las 22:00 al tomar entregas y al iniciar SMTP, y reintento con la hora actual.
- `internal/service/evaluation_reminder_shutdown_test.go`: apagado con el worker inactivo, durante un envío que termina a tiempo, con un envío que supera el plazo, y recuperación por otro worker (Postgres).
- `internal/service/evaluation_reminder_service_test.go`: ventana, corridas, estados, backoff, contenido del correo ("Hoy"/"Mañana", escape HTML).
- `internal/repository/evaluation_reminder_repository_test.go` (Postgres): corridas únicas, liberación de ítems, índices únicos, cierre de días anteriores, lease y fencing, revalidación, concurrencia y protocolo simple de producción.
- `internal/config/config_test.go`: horario y tiempos, envío apagado por defecto aunque haya credenciales, solo `true` activa, motivos sin secretos.
- `internal/mail/smtp_mailer_test.go`, `internal/identity/grpc_client_test.go`.
