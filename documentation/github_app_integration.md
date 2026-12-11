# Integración GitHub (GitHub App + webhooks)

Permite conectar un repositorio de GitHub a un grupo/proyecto: ver commits,
issues y pull requests desde la pestaña **GITHUB** del grupo, crear issues
desde la app y recibir un feed de actividad en tiempo real vía webhooks.

Vive en el microservicio **social** (`back/social`):

| Pieza | Archivo |
| --- | --- |
| Cliente GitHub App (JWT RS256, tokens de instalación, REST, OAuth, firma) | `internal/githubapp/` |
| Reglas de negocio y webhooks | `internal/service/github_service.go` |
| Persistencia | `internal/repository/github_repository.go` + `db/migrations/011_github_integration.sql` |
| Rutas HTTP | `internal/handler/http/github_handler.go` |
| Front | `front/lib/core/services/github_service.dart`, `front/lib/features/groups/group_github_tab.dart` |

## Flujo

1. Un **admin** del grupo pulsa *Conectar repositorio de GitHub* →
   `POST /groups/:id/github/install` crea un `state` aleatorio de un solo uso
   (15 min) y devuelve `https://github.com/apps/<slug>/installations/new?state=…`.
2. El admin instala la App en su cuenta u organización y elige repositorios.
3. GitHub redirige a `GET /github/callback?installation_id&setup_action&state&code`.
   Social:
   - consume el `state` (rechaza inventados, vencidos o reutilizados),
   - canjea el `code` OAuth y comprueba con `GET /user/installations` que
     **esa persona** tiene acceso al `installation_id` (así nadie puede ligar
     una instalación ajena cambiando el parámetro del redirect),
   - guarda la conexión; si la instalación da acceso a un único repositorio
     queda elegido automáticamente,
   - redirige a `GITHUB_APP_RETURN_URL?github=connected|pending|error&group_id=…`.
4. Si hay varios repositorios, el admin elige uno en la pestaña
   (`PUT /groups/:id/github/repository`).
5. Los miembros ven commits/issues/PRs y crean issues; los datos se piden a
   GitHub en cada consulta con un token de instalación (1 h, cacheado en
   memoria). **No se guardan tokens en la base.**
6. `POST /github/webhook` valida `X-Hub-Signature-256` (HMAC-SHA256 en tiempo
   constante) y registra `push`, `issues` (abierto/cerrado/reabierto) y
   `pull_request` (abierto/cerrado/fusionado/reabierto/listo para revisión)
   en el feed de los grupos conectados a ese repositorio. Reintentos de
   GitHub con el mismo `X-GitHub-Delivery` no se duplican. `installation`
   `deleted`/`suspend` borra las conexiones; `installation_repositories`
   `removed` limpia el repo elegido.

## Rutas

Con JWT (miembro del grupo salvo que se indique):

| Método | Ruta | Notas |
| --- | --- | --- |
| GET | `/groups/:id/github` | estado: `configured`, `connected`, `is_admin`, `repository` |
| POST | `/groups/:id/github/install` | **admin** → `{install_url}` |
| GET | `/groups/:id/github/repositories` | repos visibles para la instalación |
| PUT | `/groups/:id/github/repository` | **admin** `{full_name}` |
| DELETE | `/groups/:id/github` | **admin**; no desinstala la App en GitHub |
| GET | `/groups/:id/github/commits?limit=` | rama por defecto |
| GET | `/groups/:id/github/issues?state=open\|closed\|all` | sin PRs |
| POST | `/groups/:id/github/issues` | `{title, body?}` → 201 |
| GET | `/groups/:id/github/pulls?state=` | |
| GET | `/groups/:id/github/events` | últimos 30 eventos de webhook |

Públicas (las llama GitHub): `GET /github/callback`, `POST /github/webhook`.
Tras el nginx del front quedan en `https://<host>/api-social/github/...`.

Errores: `503 github_not_configured`, `404 github_not_connected`,
`409 github_repo_not_selected`, `422 github_repo_not_allowed`,
`502 github_upstream` (GitHub rechazó o falló), `401 invalid_signature`.

## Crear la GitHub App

En *GitHub → Settings → Developer settings → GitHub Apps → New GitHub App*
(o en la organización):

- **Callback URL**: `https://ti3-brojas.dev.censei.cl/api-social/github/callback`
- Marcar **Request user authorization (OAuth) during installation**
  (obligatorio: es lo que entrega el `code` para verificar la instalación).
- **Webhook URL**: `https://ti3-brojas.dev.censei.cl/api-social/github/webhook`
- **Webhook secret**: `openssl rand -hex 32` (el mismo valor en `GITHUB_WEBHOOK_SECRET`).
- **Permisos de repositorio**: Contents *Read-only*, Metadata *Read-only*,
  Issues *Read and write*, Pull requests *Read-only*.
- **Eventos**: Push, Issues, Pull request (Installation llega siempre).
- Generar una **private key** (.pem) y un **client secret**.

## Variables de entorno (servicio social)

| Variable | Obligatoria | Descripción |
| --- | --- | --- |
| `GITHUB_APP_ID` | sí | App ID numérico |
| `GITHUB_APP_SLUG` | sí | `github.com/apps/<slug>` |
| `GITHUB_APP_CLIENT_ID` / `GITHUB_APP_CLIENT_SECRET` | sí | OAuth de la App |
| `GITHUB_APP_PRIVATE_KEY` o `GITHUB_APP_PRIVATE_KEY_PATH` | sí | PEM (admite `\n` literales) o ruta al .pem |
| `GITHUB_WEBHOOK_SECRET` | sí | secreto del webhook |
| `GITHUB_APP_RETURN_URL` | no | front al que vuelve el callback |
| `GITHUB_API_BASE_URL` | no | solo GitHub Enterprise / pruebas |

Si falta alguna obligatoria, social arranca igual, lo registra en el log y la
integración responde `503 github_not_configured` (el webhook también: falla
cerrado). En Kubernetes van en `ti3-secrets` (ver bloque opcional en
`k8s/create-secrets.sh`); **nunca** se commitean valores reales.

## Base de datos

`back/social/db/migrations/011_github_integration.sql` (idempotente) crea
`social.github_install_states`, `social.github_integrations` y
`social.github_events`, todas con `ON DELETE CASCADE` al grupo. También está
reflejada en `docker/postgres/init.sql`.

## Pruebas

- `go test ./internal/githubapp/` — firma (incluido el ejemplo oficial de
  GitHub), JWT, PEM, cliente REST contra un GitHub simulado, OAuth.
- `go test ./internal/service/ -run GitHub` — flujo de instalación, permisos,
  webhooks, deduplicación, desinstalación.
- `go test ./internal/handler/http/ -run GitHub` — rutas, códigos HTTP,
  callback e instalación falsificada, firma del webhook.
- `SOCIAL_TEST_DATABASE_URL=… go test ./internal/repository/ -run GitHub` —
  repositorio contra Postgres real.
- `flutter test test/group_github_tab_test.dart` — servicio y pestaña.
