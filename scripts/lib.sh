#!/usr/bin/env bash
# Shared helpers for the scripts in this folder. Source it, don't run it.

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="$PROJECT_DIR/.env"

load_env() {
  if [[ ! -f "$ENV_FILE" ]]; then
    echo "ERROR: $ENV_FILE not found. Copy .env.example to .env and fill it in." >&2
    exit 1
  fi
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a
  TB_URL="${TB_URL:-http://localhost:8080}"
  MQTT_HOST="${MQTT_HOST:-127.0.0.1}"
  MQTT_PORT="${MQTT_PORT:-1883}"
  TEST_DEVICE_NAME="${TEST_DEVICE_NAME:-test-sensor-01}"
}

# Prints a tenant JWT for TB_TENANT_USERNAME / TB_TENANT_PASSWORD.
tb_login() {
  local body
  body="$(JQ_P="$TB_TENANT_PASSWORD" jq -n --arg u "$TB_TENANT_USERNAME" '{username: $u, password: env.JQ_P}')"
  # body on stdin, not on the command line (where any process on the server could read it)
  curl -fsS -X POST "$TB_URL/api/auth/login" \
    -H 'Content-Type: application/json' --data-binary @- <<<"$body" | jq -er '.token'
}

# tb_get <jwt> <path>  -> JSON body (fails on HTTP errors)
tb_get() {
  curl -fsS "$TB_URL$2" -H "X-Authorization: Bearer $1"
}
