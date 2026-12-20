#!/usr/bin/env bash
# End-to-end telemetry test for ThingsBoard over MQTT.
#   1. Publishes {"temperature": <VALUE>} with the device token from .env
#   2. Checks via the REST API that the device's latest temperature equals <VALUE>
#   3. Publishes with a WRONG token and checks the broker rejects it
#   4. Checks ThingsBoard is still up (HTTP 200, container running)
#
# Usage: scripts/test_telemetry.sh [VALUE]     (default: a random value 15.0-30.0)
# Needs: docker, curl, jq, a filled-in .env (see .env.example).
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_env

MOSQUITTO_IMAGE="eclipse-mosquitto:2"
TOPIC="v1/devices/me/telemetry"
VALUE="${1:-$(awk 'BEGIN{srand(); printf "%.1f", 15 + rand()*15}')}"
PASS=0; FAIL=0
ok()   { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad()  { echo "  FAIL: $*"; FAIL=$((FAIL+1)); }

mqtt_pub() {  # mqtt_pub <username/token> <json>
  docker run --rm --network host "$MOSQUITTO_IMAGE" \
    mosquitto_pub -h "$MQTT_HOST" -p "$MQTT_PORT" -q 1 -u "$1" -t "$TOPIC" -m "$2" 2>&1
}

if [[ -z "${TEST_DEVICE_TOKEN:-}" || "$TEST_DEVICE_TOKEN" == "<ACCESS_TOKEN>" ]]; then
  echo "ERROR: TEST_DEVICE_TOKEN is not set in .env (run scripts/create_test_device.sh)" >&2
  exit 1
fi

echo "[1/4] Log in and find device '$TEST_DEVICE_NAME'"
JWT="$(tb_login)" || { echo "  FAIL: login to $TB_URL failed"; exit 1; }
name_q="$(jq -rn --arg n "$TEST_DEVICE_NAME" '$n|@uri')"
DEVICE_ID="$(tb_get "$JWT" "/api/tenant/devices?deviceName=$name_q" | jq -r '.id.id // empty')"
[[ -n "$DEVICE_ID" ]] && ok "device id $DEVICE_ID" || { bad "device not found"; exit 1; }

echo "[2/4] Publish temperature=$VALUE with the valid token"
if out="$(mqtt_pub "$TEST_DEVICE_TOKEN" "{\"temperature\": $VALUE}")"; then
  ok "mosquitto_pub exited 0"
else
  bad "mosquitto_pub failed: $out"
fi

got=""
for _ in $(seq 1 10); do
  got="$(tb_get "$JWT" "/api/plugins/telemetry/DEVICE/$DEVICE_ID/values/timeseries?keys=temperature" \
         | jq -r '.temperature[0].value // empty')"
  [[ "$got" == "$VALUE" ]] && break
  sleep 1
done
[[ "$got" == "$VALUE" ]] && ok "REST API latest temperature = $got" \
                         || bad "REST API latest temperature = '${got}', expected $VALUE"

echo "[3/4] Publish with a WRONG token (must be rejected)"
WRONG="wrong-token-$RANDOM$RANDOM"
if out="$(mqtt_pub "$WRONG" '{"temperature": -999}')"; then
  bad "broker accepted the wrong token"
else
  echo "    broker said: $(echo "$out" | paste -sd' ')"
  echo "$out" | grep -qi "not authori" && ok "connection refused: not authorised" \
                                       || ok "publish failed (non-zero exit)"
fi

echo "[4/4] ThingsBoard still healthy"
code="$(curl -s -o /dev/null -w '%{http_code}' "$TB_URL")"
[[ "$code" == "200" ]] && ok "HTTP $TB_URL -> 200" || bad "HTTP $TB_URL -> $code"
if docker compose -f "$PROJECT_DIR/thingsboard/docker-compose.yml" ps --status running --services 2>/dev/null \
     | grep -qx thingsboard-ce; then
  ok "thingsboard-ce container running"
else
  bad "thingsboard-ce container not running"
fi

echo
echo "Result: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
