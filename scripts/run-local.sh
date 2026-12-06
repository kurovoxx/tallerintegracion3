#!/bin/bash
set -e
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"

if [ "${1:-}" = "--e2e" ]; then
  exec "$PROJECT_ROOT/scripts/run-e2e-local.sh"
fi

# Detecta si necesita sudo para docker
DOCKER="docker"
if ! docker ps >/dev/null 2>&1; then
  DOCKER="sudo docker"
fi

# Archivo de entorno: .env en la raíz por defecto. Se puede usar otro (p. ej.
# el de Auth) sin copiarlo ni modificarlo:
#   ENV_FILE=back/auth/.env scripts/run-local.sh
ENV_FILE="${ENV_FILE:-.env}"
COMPOSE="$DOCKER compose --env-file $ENV_FILE"

echo "=== TI3 run-local (puertos locales) ==="
echo "Usa front/lib/core/services/api_config.dart defaults http://localhost:8085"
echo "y front/nginx.conf /api-* -> auth:8080 sin dominio"
echo ""

# Asegura que el archivo de entorno existe (DOCKER_DATABASE_URL, JWT...).
if [ ! -f "$ENV_FILE" ]; then
  echo "ERROR: archivo de entorno no encontrado: $PROJECT_ROOT/$ENV_FILE"
  echo "       (usa ENV_FILE=ruta/al/.env para indicar otro)"
  exit 1
fi
echo ">> Archivo de entorno: $ENV_FILE"

# Seguridad: los contenedores usan DOCKER_DATABASE_URL (DATABASE_URL del
# archivo NO se usa en compose). Este script aplica migraciones, así que se
# niega a seguir si DOCKER_DATABASE_URL apunta a algo que no sea el Postgres
# local de compose (host "postgres"). Solo se informa el host, nunca la URL.
DOCKER_DB_URL_LOCAL="$(sed -n 's/^[[:space:]]*DOCKER_DATABASE_URL=//p' "$ENV_FILE" | tail -n1)"
DOCKER_DB_URL_LOCAL="${DOCKER_DB_URL_LOCAL%\"}"; DOCKER_DB_URL_LOCAL="${DOCKER_DB_URL_LOCAL#\"}"
if [ -n "$DOCKER_DB_URL_LOCAL" ]; then
  DOCKER_DB_HOST="$(printf '%s' "$DOCKER_DB_URL_LOCAL" | sed -E 's#^[a-z]+://([^@/]*@)?([^:/?]+).*#\2#')"
  if [ "$DOCKER_DB_HOST" != "postgres" ]; then
    echo "ERROR: DOCKER_DATABASE_URL apunta al host '$DOCKER_DB_HOST', no al Postgres local de compose."
    echo "       run-local aplica migraciones: no se ejecuta contra una base externa."
    exit 1
  fi
fi
echo ">> Base de datos de los contenedores: Postgres local de compose (ti3-postgres)"

# Fuerza build local sin dominio (ignora API_BASE_URL de .env si existe)
# Descomenta si quieres forzar relativo para web sin CORS:
# export API_BASE_URL=/api-auth
# export NOTES_BASE_URL=/api-notes
# export SOCIAL_BASE_URL=/api-social
# export ACADEMIC_BASE_URL=/api-academic

# Activa el gate de confirmación de correo cuando hay SMTP configurado.
# Si se fuerza por entorno, se respeta ese valor.
SMTP_PASSWORD_LOCAL="$(sed -n 's/^[[:space:]]*SMTP_PASSWORD=//p' "$ENV_FILE" | tail -n1)"
SMTP_PASSWORD_LOCAL="${SMTP_PASSWORD_LOCAL%\"}"; SMTP_PASSWORD_LOCAL="${SMTP_PASSWORD_LOCAL#\"}"
SMTP_PASSWORD_LOCAL="${SMTP_PASSWORD_LOCAL%\'}"; SMTP_PASSWORD_LOCAL="${SMTP_PASSWORD_LOCAL#\'}"
if [ -n "${EMAIL_VERIFICATION_REQUIRED:-}" ]; then
  export EMAIL_VERIFICATION_REQUIRED
elif [ -n "$SMTP_PASSWORD_LOCAL" ]; then
  export EMAIL_VERIFICATION_REQUIRED=true
else
  export EMAIL_VERIFICATION_REQUIRED=false
  echo "AVISO: SMTP_PASSWORD vacío en $ENV_FILE; confirmación de correo desactivada."
fi
echo ">> Confirmación de correo: EMAIL_VERIFICATION_REQUIRED=$EMAIL_VERIFICATION_REQUIRED"

echo ">> Build front local (http://localhost:8085)..."
$COMPOSE build --no-cache front

echo ">> Rebuild backends (incluye las correcciones de Notes y AI)..."
$COMPOSE build notes auth social infacadem ai

echo ">> Prepara Postgres para migraciones locales..."
$COMPOSE up -d postgres
# La imagen oficial de Postgres inicia un servidor temporal mientras aplica
# /docker-entrypoint-initdb.d y luego lo apaga antes de arrancar el servidor
# definitivo. pg_isready puede responder durante esa fase temporal; esperar
# solo por él deja una carrera con las migraciones ejecutadas abajo.
POSTGRES_INIT_READY=0
for _ in $(seq 1 120); do
  if $DOCKER logs ti3-postgres 2>&1 | grep -Eq 'PostgreSQL init process complete; ready for start up\.|Skipping initialization'; then
    POSTGRES_INIT_READY=1
    break
  fi
  sleep 1
done
if [ "$POSTGRES_INIT_READY" != "1" ]; then
  echo "ERROR: Postgres no terminó su inicialización. Revisa: $DOCKER logs ti3-postgres"
  exit 1
fi
POSTGRES_READY=0
for _ in $(seq 1 60); do
  if $DOCKER exec ti3-postgres pg_isready -U postgres >/dev/null 2>&1 && \
     $DOCKER exec ti3-postgres psql -U postgres -d postgres -v ON_ERROR_STOP=1 -Atqc 'SELECT 1' >/dev/null 2>&1; then
    POSTGRES_READY=1
    break
  fi
  sleep 1
done
if [ "$POSTGRES_READY" != "1" ]; then
  echo "ERROR: Postgres no acepta consultas. Revisa: $DOCKER logs ti3-postgres"
  exit 1
fi

# Migraciones versionadas de TODOS los servicios, en el mismo orden que el
# gate de deploy (scripts/validate-migrations.sh): auth, notes, social,
# infacadem; dentro de cada servicio en orden lexicográfico estricto
# (LC_ALL=C). Todas son idempotentes (IF NOT EXISTS, bloques DO con
# comprobación, backfills de una sola vez) y el gate las valida aplicadas
# encima de init.sql, es decir, sobre un esquema ya al día. El proyecto no
# registra migraciones aplicadas, así que un volumen antiguo se pone al día
# y uno nuevo no cambia. Auth tiene dos 006 (profile_photo_thumb y
# public_profile_id): tocan objetos distintos, no dependen entre sí y no se
# renombran porque ya están aplicadas en otros entornos.
# Incluye p. ej. Academic 005_calendar_events y 006-008 de recordatorios de
# evaluaciones (5_4_4), que deben existir antes de que arranque el worker.
for svc in auth notes social infacadem; do
  echo ">> Aplicando migraciones de $svc..."
  for migration in $(cd "$PROJECT_ROOT/back/$svc/db/migrations" && ls -1 -- *.sql | LC_ALL=C sort); do
    echo "   $migration"
    $COMPOSE exec -T postgres psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q       -f - < "$PROJECT_ROOT/back/$svc/db/migrations/$migration"
  done
done

echo ">> Levanta postgres + auth + notes + social + infacadem + ai + front..."
$COMPOSE up -d

echo ""
$COMPOSE ps
echo ""
echo "Logs: $COMPOSE logs -f"
echo "Front: http://localhost:8086  (nginx 80->front, proxea /api-auth -> auth:8080)"
echo "Auth:  http://localhost:8085/health  (directo host 8085->8080)"
echo "Notes: http://localhost:8082/health"
echo "Social:http://localhost:8083/health"
echo "Academic directo: http://localhost:8087/health  (host 8087->8081, 8081 reservado)"
echo "Academic vía nginx: http://localhost:8086/api-academic/health  (-> academic:8081)"
echo "AI directo: http://localhost:8084/health"
echo ""
echo "Test:"
echo "  curl -v http://localhost:8085/health"
echo "  curl -v http://localhost:8086/api-auth/health"
echo "  curl -v http://localhost:8087/health"
echo "  curl -v http://localhost:8086/api-academic/health"
echo "  curl -v http://localhost:8084/health"
