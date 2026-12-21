#!/usr/bin/env bash
# Extra helpers for the Phase 7 (ThingsBoard application layer) demos. Source after lib.sh.
TB_JWT="$(tb_login)" || { echo "cannot log in to ThingsBoard" >&2; exit 1; }
export TB_JWT
dev_id() { tb_device_id "$1"; }
# last_ts DEV KEY -> time (ms) of the newest stored value
last_ts() { tb_api GET "/api/plugins/telemetry/DEVICE/$(dev_id "$1")/values/timeseries?keys=$2" | jq -r ".\"$2\"[0].ts // 0"; }
# alarms DEV [STATUS] -> "type severity status" per alarm (STATUS: ACTIVE, CLEARED, ANY)
alarms() {
  tb_api GET "/api/alarm/DEVICE/$(dev_id "$1")?searchStatus=${2:-ACTIVE}&pageSize=100&page=0&sortProperty=createdTime&sortOrder=DESC" \
    | jq -r '.data[] | "\(.type) \(.severity) \(.status) \(.createdTime)"'
}
# alarms_since DEV START_MS -> alarms of DEV created after START_MS (any status)
alarms_since() { alarms "$1" ANY | awk -v s="$2" '$NF >= s {NF--; print}'; }
# wait_alarm DEV TYPE STATUS_REGEX MAX_S START_MS -> waits until an alarm of TYPE created after START_MS has that status
wait_alarm() {
  local dev=$1 type=$2 st=$3 max=$4 since=$5 i
  for ((i = 0; i <= max; i += 3)); do
    alarms "$dev" ANY | awk -v s="$since" -v t="$type" -v r="$st" '$NF >= s && index($0, t" ") == 1 && $(NF-1) ~ r {f=1} END {exit !f}' && return 0
    sleep 3
  done; return 1
}
# inject DEV JSON -> the sensor sends JSON (its values) once as its next reading
inject() { docker exec -i "$(c "$1")" sh -c 'cat > /tmp/inject.json.new && mv /tmp/inject.json.new /tmp/inject.json' <<<"$2"; }
# others_ok DEV... : the other sensors have no data gap over the demo so far
others_except() { local x d; for d in "${DEVS[@]}"; do for x in "$@"; do [[ $d == "$x" ]] && continue 2; done; echo "$d"; done; }
