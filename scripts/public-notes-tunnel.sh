#!/usr/bin/env bash
set -euo pipefail

WORKER_UPDATE_URL="${WORKER_UPDATE_URL:-https://ti3-notes-proxy.migueldbzns.workers.dev/__tunnel}"
SECRET_FILE="${SECRET_FILE:-$HOME/.config/ti3-notes-proxy/secret}"
ORIGIN="${ORIGIN:-https://ti3-brojas.dev.censei.cl}"
CLOUDFLARED="${CLOUDFLARED_BIN:-$HOME/.local/bin/cloudflared}"
STATE_FILE="${STATE_FILE:-/tmp/ti3-notes-tunnel.url}"
LOG_FILE="${LOG_FILE:-/tmp/ti3-notes-tunnel.log}"

install_cloudflared() {
  if [ -x "$CLOUDFLARED" ]; then
    return
  fi
  mkdir -p "$(dirname "$CLOUDFLARED")"
  case "$(uname -m)" in
    x86_64) arch=amd64 ;;
    aarch64 | arm64) arch=arm64 ;;
    *) echo "arquitectura no soportada: $(uname -m)" >&2; exit 1 ;;
  esac
  curl -fsSL -o "$CLOUDFLARED" "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$arch"
  chmod +x "$CLOUDFLARED"
}

publish_tunnel_url() {
  local url="$1"
  printf '%s\n' "$url" >"$STATE_FILE"
  for attempt in $(seq 1 30); do
    if curl -fsS -X POST "$WORKER_UPDATE_URL" \
      -H "X-Update-Secret: $(cat "$SECRET_FILE")" \
      -H 'Content-Type: application/json' \
      --data "{\"url\":\"$url\"}" >/dev/null; then
      echo "tunnel publicado: $url"
      return 0
    fi
    echo "no se pudo publicar el túnel, reintento $attempt/30" >&2
    sleep 10
  done
  return 1
}

install_cloudflared
child=""
trap 'if [ -n "$child" ]; then kill "$child" 2>/dev/null || true; fi; exit 0' INT TERM

while true; do
  : >"$LOG_FILE"
  "$CLOUDFLARED" tunnel --no-autoupdate --no-tls-verify \
    --http-host-header ti3-brojas.dev.censei.cl \
    --url "$ORIGIN" >"$LOG_FILE" 2>&1 &
  child=$!

  url=""
  for _ in $(seq 1 90); do
    url="$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$LOG_FILE" | tail -1 || true)"
    if [ -n "$url" ]; then
      break
    fi
    if ! kill -0 "$child" 2>/dev/null; then
      break
    fi
    sleep 1
  done

  if [ -n "$url" ]; then
    publish_tunnel_url "$url" || true
  else
    tail -20 "$LOG_FILE" >&2 || true
    echo "cloudflared no entregó URL, reintentando en 60s" >&2
  fi

  wait "$child" || true
  child=""
  sleep 60
done
