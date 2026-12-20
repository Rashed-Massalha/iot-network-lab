#!/usr/bin/env bash
# Creates the ThingsBoard device TEST_DEVICE_NAME (default "test-sensor-01") if it
# does not exist yet, and writes its access token into .env as TEST_DEVICE_TOKEN.
# The token is never printed.
#
# Usage: scripts/create_test_device.sh
set -euo pipefail
. "$(dirname "$0")/lib.sh"
load_env

JWT="$(tb_login)"
echo "Logged in to $TB_URL as $TB_TENANT_USERNAME"

name_q="$(jq -rn --arg n "$TEST_DEVICE_NAME" '$n|@uri')"
DEVICE_ID="$(curl -sS "$TB_URL/api/tenant/devices?deviceName=$name_q" \
  -H "X-Authorization: Bearer $JWT" | jq -r '.id.id // empty')"

if [[ -n "$DEVICE_ID" ]]; then
  echo "Device '$TEST_DEVICE_NAME' already exists (id $DEVICE_ID)"
else
  body="$(jq -n --arg n "$TEST_DEVICE_NAME" '{name:$n,type:"default",label:"Base environment test device"}')"
  DEVICE_ID="$(curl -fsS -X POST "$TB_URL/api/device" \
    -H "X-Authorization: Bearer $JWT" -H 'Content-Type: application/json' \
    -d "$body" | jq -er '.id.id')"
  echo "Created device '$TEST_DEVICE_NAME' (id $DEVICE_ID)"
fi

TOKEN="$(tb_get "$JWT" "/api/device/$DEVICE_ID/credentials" | jq -er '.credentialsId')"

if grep -q '^TEST_DEVICE_TOKEN=' "$ENV_FILE"; then
  tmp="$(mktemp)"
  awk -v t="$TOKEN" '/^TEST_DEVICE_TOKEN=/{print "TEST_DEVICE_TOKEN=" t; next} {print}' "$ENV_FILE" > "$tmp"
  cat "$tmp" > "$ENV_FILE" && rm -f "$tmp"
else
  echo "TEST_DEVICE_TOKEN=$TOKEN" >> "$ENV_FILE"
fi
chmod 600 "$ENV_FILE"
echo "Access token stored in $ENV_FILE as TEST_DEVICE_TOKEN (${#TOKEN} chars, not shown)"
