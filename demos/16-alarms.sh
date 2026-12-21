#!/usr/bin/env bash
# Demo 16, tb-alarms: ThingsBoard raises alarms by itself.
#   BEFORE (no alarm rules): a gas reading of 80 ppm and a humidity of 150 % are stored like any
#     other value; nobody is told.
#   AFTER: (a) the light's switch port is cut -> "Device offline" (MAJOR), cleared when it is back;
#     (b) gas 80 ppm -> "Gas leak" (CRITICAL), cleared by the next normal reading;
#     (c) humidity 150 % -> "Invalid data" (impossible value: broken or tampered sensor), cleared.
# Usage: demos/16-alarms.sh [--quiet]
. "$(dirname "$0")/lib.sh"
. "$PROJECT_DIR/demos/lib7.sh"          # after lib.sh (it sets PROJECT_DIR and cd's there)
title "alarms: offline, anomaly, invalid data"
G=factory-gas-leak; H=home-humidity; L=home-lights
PORT="$(on_node sw-home bridge fdb show br br0 | awk '$1 == "02:00:01:30:00:11" {print $3; exit}')"; PORT=${PORT:-eth5}
cleanup_demo() { on_node sw-home ip link set "$PORT" up 2>/dev/null; rm_inject; }
rm_inject() { docker exec "$(c $G)" rm -f /tmp/inject.json; docker exec "$(c $H)" rm -f /tmp/inject.json; }
new_alarms() { { alarms_since $G "$1"; alarms_since $H "$1"; alarms_since $L "$1"; } | sort -u; }

say "No alarm rules: a dangerous gas reading and an impossible humidity are just numbers in the database."
need tb-alarms=off
S="$(ms)"
inject $G '{"gas":80}'; inject $H '{"humidity":150}'
sleep 12
g="$(tb_api GET "/api/plugins/telemetry/DEVICE/$(dev_id $G)/values/timeseries?keys=gas&startTs=$S&endTs=$(ms)&limit=100" | jq -r '[.gas[]?.value] | map(tonumber) | max // 0')"
echo "stored: highest gas value since the injection: $g ppm" | show
n="$(new_alarms "$S" | grep -c .)"
[[ $n == 0 ]] && pass "BEFORE: gas 80 ppm and humidity 150 % raise no alarm" || { fail "BEFORE: $n alarms"; new_alarms "$S" | show; }

say "Alarm rules on: they are part of each device profile (Profiles -> Device profiles -> <profile> -> Alarm rules)."
need tb-alarms=on
sleep 3   # rules are loaded by the calculated field service

say "(b) Gas leak: factory-gas-leak reports 80 ppm (limit 50)."
S="$(ms)"; inject $G '{"gas":80}'
wait_alarm $G "Gas leak" ACTIVE 30 "$S" && pass "AFTER: 'Gas leak' CRITICAL alarm raised" || fail "AFTER: no 'Gas leak' alarm within 30 s"
alarms $G ANY | awk -v s="$S" '$NF >= s {NF--; print}' | show
wait_alarm $G "Gas leak" CLEARED 30 "$S" && pass "AFTER: cleared by itself by the next normal reading" || fail "AFTER: 'Gas leak' not cleared within 30 s"

say "(c) Invalid data: home-humidity reports 150 % (impossible)."
S="$(ms)"; inject $H '{"humidity":150}'
wait_alarm $H "Invalid data" ACTIVE 30 "$S" && pass "AFTER: 'Invalid data' alarm raised" || fail "AFTER: no 'Invalid data' alarm within 30 s"
wait_alarm $H "Invalid data" CLEARED 30 "$S" && pass "AFTER: cleared by the next valid reading" || fail "AFTER: 'Invalid data' not cleared within 30 s"
alarms $H ANY | awk -v s="$S" '$NF >= s {NF--; print}' | show

say "(a) Device offline: the light's switch port ($PORT on sw-home) is cut. ThingsBoard marks a device inactive 30 s after its last message (and checks every few seconds)."
S="$(ms)"; on_node sw-home ip link set "$PORT" down
T="$(ms)"
if wait_alarm $L "Device offline" ACTIVE 120 "$S"; then pass "AFTER: 'Device offline' alarm $(( ($(ms) - T) / 1000 )) s after the cut"; else fail "AFTER: no 'Device offline' alarm within 120 s"; fi
on_node sw-home ip link set "$PORT" up; T="$(ms)"
if wait_alarm $L "Device offline" CLEARED 90 "$S"; then pass "AFTER: cleared $(( ($(ms) - T) / 1000 )) s after the port came back"; else fail "AFTER: 'Device offline' not cleared within 90 s"; fi
alarms $L ANY | awk -v s="$S" '$NF >= s {NF--; print}' | show
sensors_ok 60
