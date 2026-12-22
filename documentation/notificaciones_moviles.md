# Avisos móviles de Sigma Academy

En Android o iOS, inicia sesión, abre la campana, toca **Activar avisos móviles** y acepta el permiso del sistema. Si lo rechazaste y el sistema ya no pregunta, habilítalo en los ajustes del celular y vuelve a activar los avisos.

Tocar un aviso abre la bandeja de notificaciones, aunque la app estuviera cerrada. Si Android agrupó varios, tocar el grupo solo abre la app: despliégalo y toca uno.

## Qué avisos llegan

| Aviso | Cuándo | Con la app cerrada |
| --- | --- | --- |
| Recordatorio de reunión | 15 minutos antes, para las próximas 60 reuniones | Sí. Con Firebase, el push de la reunión nueva lo programa sin abrir la app; sin Firebase, solo si se programó en la última sincronización |
| Reunión o invitación nueva, con Firebase | Al crearse (push desde Social) | Sí |
| Reunión o invitación nueva, sin Firebase | Al sincronizar: cada minuto con la app abierta, al volver a ella y al cerrar la bandeja | No |

- La primera sincronización registra la bandeja actual sin anunciar mensajes antiguos.
- Android puede retrasar los recordatorios por ahorro de batería.
- Los cambios de horario y las cancelaciones no generan push: el recordatorio se corrige en la siguiente sincronización.
- El push no incluye títulos, grupos, enlaces ni nombres; solo indica si es una reunión o una invitación y, en las reuniones, su ID y su hora. Por eso el recordatorio programado desde un push dice «Tienes una reunión en 15 minutos.» en vez del título.
- Si fuerzas la detención de la app en Android o la cierras deslizándola en iOS, el sistema puede no despertarla y el recordatorio se programa al volver a abrirla.
- **Desactivar avisos** o cerrar sesión elimina los avisos, los recordatorios y el registro del dispositivo. La bandeja de Social sigue disponible.

## Configurar Firebase

Sin estos pasos todo compila y funciona, pero solo con avisos locales.

1. Crea un proyecto en [Firebase Console](https://console.firebase.google.com) y registra las apps:
   - Android: `cl.uct.taller_integracion_front`
   - iOS: `cl.uct.tallerIntegracionFront`
2. **Android**: descarga `google-services.json` en `front/android/app/`. Git lo ignora. El APK de GitHub Actions todavía no lo incluye, así que usa solo avisos locales.
3. **iOS** (requiere Mac): agrega `GoogleService-Info.plist` al target Runner desde Xcode, activa *Push Notifications* y sube la clave APNs a Firebase.
4. **Social**: en *Configuración del proyecto → Cuentas de servicio*, genera una clave privada y define estas variables:
   - `FCM_PROJECT_ID`: ID del proyecto.
   - `FCM_CREDENTIALS_JSON`: contenido del JSON. En `.env` va en una sola línea y entre comillas simples. Si está vacía se usa `GOOGLE_APPLICATION_CREDENTIALS`.
5. Aplica `back/social/db/migrations/012_push_notifications.sql` en las bases existentes. `scripts/run-local.sh` ya lo hace en local.

En Pillán van en un secreto aparte, `ti3-fcm`, que solo lee Social. Créalo, aplica el `envFrom` de `social` que está en `k8s/manifests.yaml` y reinicia:

```bash
kubectl create secret generic ti3-fcm -n student-brojas --from-literal=FCM_PROJECT_ID=<project-id> --from-file=FCM_CREDENTIALS_JSON=<ruta-del-json>
kubectl rollout restart deployment/social -n student-brojas
```

La clave privada permite enviar avisos a todos los usuarios: no la subas al repositorio.

## Cómo funciona el push

1. La app registra su token con `PUT /push/device`. Un token pertenece a una sola cuenta.
2. Los triggers de `social.meeting_notifications` y `social.group_invitations` agregan un trabajo por dispositivo a `social.push_jobs`, en la misma transacción que la notificación.
3. `PushService` (`back/social/internal/service/push.go`) envía los trabajos a FCM. Reintenta los fallos temporales hasta 6 veces y borra los tokens dados de baja.
4. Antes de enviar, Social descarta lo que ya no corresponde: notificación leída, reunión pasada, invitación respondida o dispositivo que cambió de cuenta.
5. Al recibir una reunión en segundo plano, `MobileNotifications.remindFromPush` programa el recordatorio. Usa la misma clave que la sincronización, así que no se duplica al abrir la app.

## Prueba en un celular

1. Activa los avisos y espera a que se cargue la bandeja.
2. Con Firebase configurado, cierra la app. Sin Firebase, déjala abierta.
3. Desde otra cuenta, envía una invitación y crea una reunión para dentro de 20 minutos en un grupo compartido.
4. Comprueba que cada novedad aparezca una sola vez y que al tocarla se abra la bandeja.
5. Con Firebase, no vuelvas a abrir la app y comprueba el recordatorio. Sin Firebase, ábrela para sincronizar y ciérrala antes.
6. Repite cerrando sesión antes del recordatorio. El celular no debe mostrarlo.

## Tests

- `front`: `flutter test test/mobile_notifications_test.dart` (canal nativo simulado).
- `back/social`: `go test ./... -run Push -count=1`. Los de cola y registro necesitan `SOCIAL_TEST_DATABASE_URL`.
