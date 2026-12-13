#!/usr/bin/env bash
# Template, no valores reales acá (no se versiona secretos).
# Completar y correr una vez antes del primer `kubectl apply -f k8s/manifests.yaml`.
#
# SMTP_* los usan auth (confirmación de correo y recuperación de contraseña)
# e infacadem (recordatorios de evaluaciones, 5_4_4), ambos vía envFrom.
# Sin SMTP_USERNAME/SMTP_PASSWORD esos envíos quedan apagados (se registra
# el motivo al arrancar). Para revisar qué claves tiene el secreto real sin
# imprimir valores (muestra nombres y tamaños):
#   kubectl describe secret ti3-secrets -n student-brojas
# SMTP_FROM vacío = se usa SMTP_USERNAME como remitente; completar solo si
# el proveedor exige otro remitente (no dejar un texto de ejemplo: un valor
# inválido apaga los envíos de auth e infacadem).
set -euo pipefail

kubectl create secret generic ti3-secrets -n student-brojas \
  --from-literal=DATABASE_URL="postgresql://postgres:<POSTGRES_PASSWORD de postgres-auth>@postgres:5432/postgres?sslmode=disable" \
  --from-literal=DIRECT_URL="postgresql://postgres:<POSTGRES_PASSWORD de postgres-auth>@postgres:5432/postgres?sslmode=disable" \
  --from-literal=JWT_SECRET="<secreto HS256 comun a auth/notes/social: openssl rand -hex 32>" \
  --from-literal=INTERNAL_API_KEY="dev-internal-key-change-me" \
  --from-literal=GOOGLE_CLIENT_ID="<pegar de .env / Cloud Console>" \
  --from-literal=GOOGLE_CLIENT_SECRET="<pegar de .env / Cloud Console>" \
  --from-literal=GEMINI_API_KEY="<opcional: clave Gemini para el pod de IA; vacío = modo mock>" \
  --from-literal=GOOGLE_REDIRECT_URI="https://ti3-brojas.dev.censei.cl/auth/google/callback" \
  --from-literal=SMTP_HOST="smtp.gmail.com" \
  --from-literal=SMTP_PORT="587" \
  --from-literal=SMTP_TLS_MODE="starttls" \
  --from-literal=SMTP_USERNAME="<cuenta remitente, p. ej. sigmaacademy.noreply@gmail.com>" \
  --from-literal=SMTP_PASSWORD="<contraseña de aplicación SMTP; nunca la versiones>" \
  --from-literal=SMTP_FROM="" \
  --from-literal=SMTP_FROM_NAME="Sigma Academy" \
  --dry-run=client -o yaml | kubectl apply -f -


# OPCIONAL: integración GitHub App (pestaña GitHub de los grupos). Se agrega
# como patch a ti3-secrets para no tocar el resto. Ver
# documentation/github_app_integration.md. Descomentar y completar:
# kubectl patch secret ti3-secrets -n student-brojas --type merge -p "$(cat <<JSON
# {"stringData": {
#   "GITHUB_APP_ID": "<App ID>",
#   "GITHUB_APP_SLUG": "<slug de github.com/apps/<slug>>",
#   "GITHUB_APP_CLIENT_ID": "<Client ID>",
#   "GITHUB_APP_CLIENT_SECRET": "<Client secret; nunca lo versiones>",
#   "GITHUB_WEBHOOK_SECRET": "<openssl rand -hex 32; el mismo en la App>",
#   "GITHUB_APP_PRIVATE_KEY": "$(awk 'NF {printf "%s\\n", $0}' ruta/a/la-app.private-key.pem)"
# }}
# JSON
# )"

# Secreto compartido con el Worker Cloudflare "ti3-notes-proxy" para enlaces
# públicos. Debe coincidir con `wrangler secret put UPDATE_SECRET` del Worker.
kubectl create secret generic notes-tunnel -n student-brojas \
  --from-literal=UPDATE_SECRET="<openssl rand -hex 32; el mismo valor en el Worker Cloudflare>" \
  --dry-run=client -o yaml | kubectl apply -f -

# Con tu propio PAT GitHub (scope read:packages), para que el cluster baje las imágenes privadas:
kubectl create secret docker-registry ghcr-cred -n student-brojas \
  --docker-server=ghcr.io \
  --docker-username=pvcdf \
  --docker-password="<tu PAT>" \
  --dry-run=client -o yaml | kubectl apply -f -
