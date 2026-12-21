#!/usr/bin/env bash
# tb-alarms (Phase 7, ThingsBoard): alarm rules on the 16 sensor device profiles, built from
# configs/thingsboard/alarm-rules.json by scripts/tb_alarm_rules.py:
#   "Device offline" (all profiles)  active == false -> alarm, active == true -> cleared
#   anomalies (9 rules)              thresholds far outside the normal ranges
#   "Invalid data" (all profiles)    physically impossible values (tampered or broken device)
# In ThingsBoard 4.3 an alarm rule is a calculated field of type ALARM on the device profile.
# Rules made by this script carry additionalInfo.iotLab = <hash>; nothing else is touched.
#   on:  creates missing rules, replaces changed ones, deletes old project rules
#   off: deletes the project's rules (existing alarms stay in the alarm history)
# Usage: security/tb-alarms.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
MEASURE=tb-alarms
case "${1:-}" in on|off|status) ;; *) echo "usage: security/$MEASURE.sh on|off|status" >&2; exit 2;; esac
TB_JWT="$(tb_login)" || { echo "$MEASURE: ERROR: cannot log in to ThingsBoard" >&2; exit 1; }
export TB_JWT

TMPD="$(mktemp -d)"; trap 'rm -rf "$TMPD"' EXIT
python3 scripts/tb_alarm_rules.py > "$TMPD/wanted" || { echo "$MEASURE: ERROR building the rules" >&2; exit 1; }
# profile name -> id
tb_api GET "/api/deviceProfiles?pageSize=100&page=0" | jq -r '.data[] | "\(.name) \(.id.id)"' > "$TMPD/profiles"
# existing project rules: "<profileId>|<name>|<sha>|<cfId>"
tb_api GET "/api/alarm/rules?pageSize=1000&page=0" \
  | jq -r '.data[] | select(.additionalInfo.iotLab? != null) | "\(.entityId.id)|\(.name)|\(.additionalInfo.iotLab)|\(.id.id)"' > "$TMPD/have"
pid_of() { awk -v n="$1" '$1 == n {print $2}' "$TMPD/profiles"; }
# wanted keys "<profileId>|<name>|<sha>"
while IFS= read -r l; do
  p="$(jq -r .profile <<<"$l")"; id="$(pid_of "$p")"
  [[ -n "$id" ]] || { echo "$MEASURE: ERROR: device profile $p not found (scripts/provision_tb.sh)" >&2; exit 1; }
  echo "$id|$(jq -r '.name + "|" + .sha' <<<"$l")"
done < "$TMPD/wanted" > "$TMPD/want_keys"
n_want="$(wc -l < "$TMPD/want_keys")"; n_have="$(wc -l < "$TMPD/have")"
n_same="$(cut -d'|' -f1-3 "$TMPD/have" | sort | comm -12 - <(sort "$TMPD/want_keys") | wc -l)"

case $1 in
status)
  if [[ $n_same == "$n_want" && $n_have == "$n_want" ]]; then echo "$MEASURE: on ($n_want alarm rules on 16 device profiles)"
  elif [[ $n_have == 0 ]]; then echo "$MEASURE: off"
  else echo "$MEASURE: partial ($n_same of $n_want rules as wanted, $n_have project rules in ThingsBoard)"; fi;;
on)
  if [[ $n_same == "$n_want" && $n_have == "$n_want" ]]; then echo "$MEASURE: on (no change)"; exit 0; fi
  changed=0
  # delete project rules that are not wanted as they are (changed or obsolete)
  while IFS='|' read -r pid name sha cf; do
    grep -qxF "$pid|$name|$sha" "$TMPD/want_keys" && continue
    tb_api DELETE "/api/calculatedField/$cf" </dev/null >/dev/null || { echo "$MEASURE: ERROR deleting rule $name" >&2; exit 1; }
    changed=$((changed + 1))
  done < "$TMPD/have"
  # create the missing ones
  while IFS= read -r l; do
    p="$(jq -r .profile <<<"$l")"; pid="$(pid_of "$p")"; key="$pid|$(jq -r '.name + "|" + .sha' <<<"$l")"
    grep -qxF "$key" <(cut -d'|' -f1-3 "$TMPD/have") && continue   # no pipe: pipefail + grep -q
    jq --arg pid "$pid" '.body + {entityId: {entityType: "DEVICE_PROFILE", id: $pid}}' <<<"$l" \
      | tb_api POST /api/calculatedField >/dev/null \
      || { echo "$MEASURE: ERROR creating rule '$(jq -r .name <<<"$l")' on $p" >&2; exit 1; }
    changed=$((changed + 1))
  done < "$TMPD/wanted"
  echo "$MEASURE: on (changed: $changed alarm rules)";;
off)
  [[ $n_have == 0 ]] && { echo "$MEASURE: off (no change)"; exit 0; }
  while IFS='|' read -r _ name _ cf; do
    tb_api DELETE "/api/calculatedField/$cf" </dev/null >/dev/null || { echo "$MEASURE: ERROR deleting rule $name" >&2; exit 1; }
  done < "$TMPD/have"
  echo "$MEASURE: off (changed: $n_have alarm rules deleted)";;
esac
