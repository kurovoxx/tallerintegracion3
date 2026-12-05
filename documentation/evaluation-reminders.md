# Recordatorios de evaluaciones por correo (5_4_4)

Cada estudiante con evaluaciones pendientes para mañana recibe **un único correo resumen**, enviado el día anterior desde las **09:00 de America/Santiago**. No hay recordatorio a 7 días en esta iteración.

## Decisiones

| Decisión | Motivo |
|---|---|
| El worker vive en **infacadem (Academic)** | Qué recordar, cuándo y con qué preferencia es lógica académica: los datos (`academic.grades.scheduled_date`), el estado de envío y la preferencia quedan en el schema `academic`. Auth no conoce evaluaciones. |
| Auth sigue siendo la fuente del correo | Academic resuelve correo y verificación con `IdentityService.LookupUsers` (gRPC + `x-internal-key`). Se agregó el campo aditivo `email_verified` (campo 6) al mensaje `User`. |
| Mailer copiado de Auth (`internal/mail`) | Los servicios no se importan entre sí (AGENTS.md); Social ya tiene su propio mailer. Es el `SMTPMailer` de Sprint 3 con `Send(Message)` y `Message-ID` opcional. |
| Preferencia en `academic.notification_settings` | Activada por defecto: sin fila = `true`, sin backfill. `GET/PATCH /notification-settings/me`. |
| Misma fuente que el calendario | Se recuerdan las mismas evaluaciones que el calendario del curso (5_2_2) muestra con fecha: `scheduled_date` del día, `status = 'pending'` y `score IS NULL`, incluidas subnotas. |
| No se envía a cuentas sin verificar | `email_verified = false` → `skipped` con `reason = email_unverified`. |

## Tablas (migración `006_evaluation_reminders.sql`)

- `academic.evaluation_reminder_deliveries`: un correo resumen (usuario + fecha de las evaluaciones) con `status`, `attempts`, `next_attempt_at`, `locked_until`, `reason`, `last_error`, `sent_at`.
- `academic.evaluation_reminder_items`: evaluaciones incluidas. `UNIQUE (grade_id, scheduled_date)`: una evaluación se recuerda a lo más una vez por fecha. `grade_id` tiene `ON DELETE CASCADE`.

### Estados

```
pending ──claim──▶ processing ──▶ sent      (SMTP aceptó)
   ▲                   │      ──▶ skipped   (no corresponde: ver reason)
   └──── reintento ────┤      ──▶ failed    (rechazo permanente o intentos agotados)
                       └─ lease vencido (proceso caído) ─▶ se retoma
```

`reason` de los finales: `email_unverified`, `disabled`, `no_evaluations`, `user_not_found`, `no_email`, `expired`, `max_attempts`, `smtp_rejected`.

## Ciclo del worker (`EvaluationReminderService.RunOnce`)

Corre al arrancar y cada `EVALUATION_REMINDER_INTERVAL` (5 min) en **cada réplica**; todo el estado está en Postgres.

1. **Planificar** (solo si la hora local ≥ `EVALUATION_REMINDER_SEND_HOUR`): para la fecha de mañana, una delivery `pending` por usuario con sus evaluaciones aún no recordadas y la preferencia activa. Serializado entre réplicas con `pg_advisory_xact_lock`. Si el servicio estuvo caído a las 09:00, planifica al volver ese mismo día.
2. **Tomar** de a una (`ClaimNext`): `pending` con `next_attempt_at` vencido o `processing` con lease vencido → `processing`, `attempts + 1`, lease de 5 min. `FOR UPDATE SKIP LOCKED` evita que dos réplicas tomen la misma.
3. **Revalidar** justo antes de enviar: fecha ya llegada → `expired`; preferencia desactivada → `disabled`; evaluaciones que ya no existen, cambiaron de fecha o tienen nota quedan fuera (si no queda ninguna → `no_evaluations`).
4. **Destinatario** vía Auth: inexistente, sin verificar o sin correo → `skipped`. Auth no responde → reintento.
5. **Enviar**: OK → `sent`. Rechazo permanente (5xx del destinatario, dirección inválida) → `failed`. Fallo transitorio → `pending` con backoff 5, 10, 20, 40 min (tope 1 h); al 5.º intento → `failed`.
6. **Cerrar** con fencing: `Finish` solo actualiza si la fila sigue en `processing` con el mismo `attempts` con que se tomó; un worker cuyo lease venció no pisa al que la retomó. El cierre usa un contexto propio, para registrar `sent` aunque la pasada haya vencido.

### Casos de borde

- **Evaluación agregada tarde** (después del envío de las 09:00, para mañana): genera un segundo resumen solo con ella.
- **Fecha cambiada**: la nueva fecha genera su propio recordatorio; la anterior se descarta al revalidar.
- **Eliminada**: el ítem se borra en cascada.
- **Preferencia o verificación cambiadas tras un `skipped`**: ese día ya no se reenvía (los ítems quedan registrados).

## Límite conocido: SMTP no garantiza exactamente un envío

Si el proceso cae **después** de que el servidor SMTP aceptó el correo y **antes** de marcar `sent`, al vencer el lease otra pasada lo reenvía: el estudiante puede recibir el mismo resumen dos veces. Es inevitable sin soporte del proveedor. Se mitiga con una ventana corta (lease de 5 min, timeout SMTP de 10 s) y un `Message-ID` estable por delivery (`evaluation-reminder-<id>@<dominio del remitente>`), que algunos clientes usan para agrupar duplicados.

## Configuración (infacadem)

| Variable | Defecto | Uso |
|---|---|---|
| `EVALUATION_REMINDERS_ENABLED` | `true` | Apaga el worker sin tocar el resto. |
| `EVALUATION_REMINDER_SEND_HOUR` | `9` | Hora local (America/Santiago, tzdata embebido) desde la que se planifica. |
| `EVALUATION_REMINDER_INTERVAL` | `5m` | Frecuencia de pasadas (mínimo 1m). |
| `IDENTITY_GRPC_ADDR` | `auth:9080` (compose/k8s) | IdentityService. |
| `INTERNAL_API_KEY` | — | `x-internal-key` hacia Auth. |
| `SMTP_*` | mismos que Auth | Sin `SMTP_PASSWORD` el worker no arranca y lo registra en el log. |

En Kubernetes, `SMTP_*` e `INTERNAL_API_KEY` llegan por `envFrom: ti3-secrets` (como en Auth).

## Despliegue

Aplicar sobre bases existentes, en orden: `back/infacadem/db/migrations/005_notification_settings.sql` y `006_evaluation_reminders.sql` (idempotentes). `docker/postgres/init.sql` ya las incluye para bases nuevas. Auth debe desplegarse con el campo `email_verified`: un Auth anterior lo deja en `false` y Academic no enviaría a nadie (falla cerrado).

## Tests

- `back/infacadem/internal/service/evaluation_reminder_service_test.go`: hora de Chile, resumen único, estados finales, backoff, agotamiento, rechazo permanente, fencing y contenido del correo.
- `back/infacadem/internal/repository/evaluation_reminder_repository_test.go` (opt-in `ACADEMIC_TEST_DATABASE_URL`): planificación e idempotencia, evaluación tardía, preferencia, lease y recuperación, fencing, reintentos, revalidación, concurrencia entre réplicas y protocolo simple de producción.
- `back/infacadem/internal/mail/smtp_mailer_test.go`, `internal/identity/grpc_client_test.go`.
