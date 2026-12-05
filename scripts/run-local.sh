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
COMPOSE="$DOCKER compose"

echo "=== TI3 run-local (puertos locales) ==="
echo "Usa front/lib/core/services/api_config.dart defaults http://localhost:8085"
echo "y front/nginx.conf /api-* -> auth:8080 sin dominio"
echo ""

# Asegura .env principal con DATABASE_URL etc. existe
if [ ! -f .env ]; then
  echo "ERROR: .env no encontrado en $PROJECT_ROOT/.env (necesario para DOCKER_DATABASE_URL, JWT...)"
  exit 1
fi

# Fuerza build local sin dominio (ignora API_BASE_URL de .env si existe)
# Descomenta si quieres forzar relativo para web sin CORS:
# export API_BASE_URL=/api-auth
# export NOTES_BASE_URL=/api-notes
# export SOCIAL_BASE_URL=/api-social
# export ACADEMIC_BASE_URL=/api-academic

# Activa el gate de confirmación de correo cuando hay SMTP configurado.
# Si se fuerza por entorno, se respeta ese valor.
SMTP_PASSWORD_LOCAL="$(sed -n 's/^[[:space:]]*SMTP_PASSWORD=//p' .env | tail -n1)"
SMTP_PASSWORD_LOCAL="${SMTP_PASSWORD_LOCAL%\"}"; SMTP_PASSWORD_LOCAL="${SMTP_PASSWORD_LOCAL#\"}"
SMTP_PASSWORD_LOCAL="${SMTP_PASSWORD_LOCAL%\'}"; SMTP_PASSWORD_LOCAL="${SMTP_PASSWORD_LOCAL#\'}"
if [ -n "${EMAIL_VERIFICATION_REQUIRED:-}" ]; then
  export EMAIL_VERIFICATION_REQUIRED
elif [ -n "$SMTP_PASSWORD_LOCAL" ]; then
  export EMAIL_VERIFICATION_REQUIRED=true
else
  export EMAIL_VERIFICATION_REQUIRED=false
  echo "AVISO: SMTP_PASSWORD vacío en .env; confirmación de correo desactivada."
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

# Volúmenes locales creados antes del PR de confirmación no tienen 007/008.
# Son idempotentes: en una base nueva init.sql ya las incluye.
echo ">> Aplicando migraciones de confirmación de correo (007/008)..."
for migration in 007_email_verification.sql 008_email_verification_backfill.sql; do
  echo "   $migration"
  $COMPOSE exec -T postgres psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q \
    -f - < "$PROJECT_ROOT/back/auth/db/migrations/$migration"
done

# Seguimiento e invitaciones a grupos (Auth 009 / Social 009).
echo ">> Aplicando migraciones de seguidos e invitaciones..."
$COMPOSE exec -T postgres psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q \
  -f - < "$PROJECT_ROOT/back/auth/db/migrations/009_user_follows.sql"
$COMPOSE exec -T postgres psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q \
  -f - < "$PROJECT_ROOT/back/social/db/migrations/009_group_invitations.sql"

# Permisos delegados y switch "para todo el grupo" (Social). Idempotentes.
echo ">> Aplicando migraciones de permisos de grupos (Social 006/007/008)..."
for migration in 006_member_permissions.sql 007_group_member_defaults.sql 008_member_permission_denials.sql; do
  echo "   $migration"
  $COMPOSE exec -T postgres psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q \
    -f - < "$PROJECT_ROOT/back/social/db/migrations/$migration"
done

# Academic (infacadem): todas las migraciones versionadas, en orden
# lexicográfico estricto (LC_ALL=C), igual que scripts/validate-migrations.sh.
# Son idempotentes (IF NOT EXISTS / ON CONFLICT DO NOTHING) y el proyecto no
# registra migraciones aplicadas en ninguna tabla, así que re-aplicarlas en
# un volumen existente no cambia nada. Incluye p. ej. 005_calendar_events y
# 006-008 de recordatorios de evaluaciones (5_4_4), que deben existir antes de
# que arranque el worker de infacadem.
echo ">> Aplicando migraciones de Academic (infacadem)..."
for migration in $(cd "$PROJECT_ROOT/back/infacadem/db/migrations" && ls -1 -- *.sql | LC_ALL=C sort); do
  echo "   $migration"
  $COMPOSE exec -T postgres psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q \
    -f - < "$PROJECT_ROOT/back/infacadem/db/migrations/$migration"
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
