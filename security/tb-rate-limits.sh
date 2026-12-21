#!/usr/bin/env bash
# tb-rate-limits (Phase 7, ThingsBoard): message rate limits in the tenant profile "Default"
# (system administrator setting, ThingsBoard 4.3 field names):
#   transportDeviceTelemetryMsgRateLimit   per device: at most 20 telemetry messages per second
#                                          and 600 per minute       -> "20:1,600:60"
#   transportTenantTelemetryMsgRateLimit   whole tenant backstop: 300 per second, 12000 per
#                                          minute                    -> "300:1,12000:60"
# Format "<messages>:<seconds>,...": every pair is a separate limit, all must hold.
# Normal sensor: 1 message per 5 s. After an outage a sensor resends its backlog at most
# 5 messages per second (sensors/sensor.sh), next to its live readings, so even a full
# 1-hour backlog (720 readings) stays below both limits; 18 sensors resending at once use
# about 90 per second.
#   off: both fields empty (ThingsBoard's default: no limit)
# Usage: security/tb-rate-limits.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
MEASURE=tb-rate-limits
DEVICE_LIMIT="20:1,600:60"
TENANT_LIMIT="300:1,12000:60"
case "${1:-}" in on|off|status) ;; *) echo "usage: security/$MEASURE.sh on|off|status" >&2; exit 2;; esac
TB_SYS_JWT="$(tb_sys_login)" || { echo "$MEASURE: ERROR: cannot log in as system administrator" >&2; exit 1; }
export TB_SYS_JWT

profile() { tb_sys_api GET "/api/tenantProfiles?pageSize=20&page=0" | jq -er '.data[] | select(.name == "Default")'; }
P="$(profile)" || { echo "$MEASURE: ERROR: tenant profile Default not found" >&2; exit 1; }
dev="$(jq -r '.profileData.configuration.transportDeviceTelemetryMsgRateLimit // ""' <<<"$P")"
ten="$(jq -r '.profileData.configuration.transportTenantTelemetryMsgRateLimit // ""' <<<"$P")"
set_limits() {  # set_limits DEVICE TENANT ("" = no limit)
  jq --arg d "$1" --arg t "$2" '.profileData.configuration.transportDeviceTelemetryMsgRateLimit = (if $d == "" then null else $d end)
                              | .profileData.configuration.transportTenantTelemetryMsgRateLimit = (if $t == "" then null else $t end)' <<<"$P" \
    | tb_sys_api POST /api/tenantProfile >/dev/null
}

case $1 in
status)
  if [[ $dev == "$DEVICE_LIMIT" && $ten == "$TENANT_LIMIT" ]]; then echo "$MEASURE: on (device $dev, tenant $ten)"
  elif [[ -z $dev && -z $ten ]]; then echo "$MEASURE: off"
  else echo "$MEASURE: partial (device '${dev}', tenant '${ten}')"; fi;;
on)
  if [[ $dev == "$DEVICE_LIMIT" && $ten == "$TENANT_LIMIT" ]]; then echo "$MEASURE: on (no change)"; exit 0; fi
  set_limits "$DEVICE_LIMIT" "$TENANT_LIMIT" && echo "$MEASURE: on (changed: tenant profile Default)" \
    || { echo "$MEASURE: ERROR while saving the tenant profile" >&2; exit 1; };;
off)
  if [[ -z $dev && -z $ten ]]; then echo "$MEASURE: off (no change)"; exit 0; fi
  set_limits "" "" && echo "$MEASURE: off (changed: tenant profile Default)" \
    || { echo "$MEASURE: ERROR while saving the tenant profile" >&2; exit 1; };;
esac
