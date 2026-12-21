#!/usr/bin/env bash
# Removes the ThingsBoard demo data the project does not use (Phase 7, step 0; list approved by
# the project owner on 2026-12-21). Idempotent: deletes only the items named below, by exact
# name, and reports "absent" for items that are already gone. A second run deletes nothing.
#
# Kept on purpose:
#   - customer "Customer A" with user customer@thingsboard.org: tests/phase0.sh checks that this
#     user's demo password is refused and the one in .env works (demo 18 too)
#   - test-sensor-01, device profile "default", asset profile "default"
#   - Root Rule Chain, Edge Root Rule Chain, the dashboards "Rule Engine Statistics",
#     "Firmware", "Software" and the notification rules (ThingsBoard creates them for every tenant)
#   - everything scripts/provision_tb.sh creates
# Back up the database first (docs/thingsboard-guide.md, 3.8): deleting a device also deletes
# its telemetry and alarms.
#
# Usage: scripts/tb_cleanup_demo.sh
set -euo pipefail
. "$(dirname "$0")/lib.sh"
load_env
JWT="$(tb_login)"

DEVICES=("Test Device A1" "Test Device A2" "Test Device A3" "Test Device B1" "Test Device C1"
         "DHT11 Demo Device" "Raspberry Pi Demo Device" "Thermostat T1" "Thermostat T2")
DASHBOARDS=("Thermostats")
DEVICE_PROFILES=("thermostat")
RULE_CHAINS=("Thermostat")
CUSTOMER_USERS=("Customer A|customerA@thingsboard.org")   # "customer|email": user only, customer stays
CUSTOMERS=("Customer B" "Customer C")                    # deleting a customer deletes its users

api() {  # api METHOD PATH -> sets BODY, HTTP
  local tmp; tmp="$(mktemp)"
  HTTP="$(curl -sS -o "$tmp" -w '%{http_code}' -X "$1" "$TB_URL$2" -H "X-Authorization: Bearer $JWT")"
  BODY="$(cat "$tmp")"; rm -f "$tmp"
}
urlenc() { jq -rn --arg v "$1" '$v|@uri'; }
DELETED=0
del() {  # del KIND NAME ID PATH
  if [[ -z "$3" ]]; then printf '  %-8s %s %s\n' absent "$1" "$2"; return; fi
  api DELETE "$4"
  [[ "$HTTP" == 2* ]] || { echo "ERROR: delete $1 '$2' -> HTTP $HTTP: $(jq -r '.message? // .' <<<"$BODY" | head -c 200)" >&2; exit 1; }
  printf '  %-8s %s %s\n' deleted "$1" "$2"; DELETED=$((DELETED + 1))
}
# exact-name lookup in a paged list: find PATH_WITH_TEXTSEARCH JQ_NAME_FIELD NAME -> id or ""
find_id() {
  api GET "$1"; [[ "$HTTP" == 200 ]] || { echo ""; return; }
  jq -r --arg n "$3" ".data[] | select($2 == \$n) | .id.id" <<<"$BODY" | head -1
}

echo "Devices"
for n in "${DEVICES[@]}"; do
  api GET "/api/tenant/devices?deviceName=$(urlenc "$n")"; id=""; [[ "$HTTP" == 200 ]] && id="$(jq -r .id.id <<<"$BODY")"
  [[ "$n" == test-sensor-01 || "$n" =~ ^(home|factory|farm)- ]] && { echo "ERROR: refusing to delete $n" >&2; exit 1; }
  del device "$n" "$id" "/api/device/$id"
done
echo "Dashboards"
for n in "${DASHBOARDS[@]}"; do
  id="$(find_id "/api/tenant/dashboards?pageSize=100&page=0&textSearch=$(urlenc "$n")" .title "$n")"
  del dashboard "$n" "$id" "/api/dashboard/$id"
done
echo "Device profiles"
for n in "${DEVICE_PROFILES[@]}"; do
  id="$(find_id "/api/deviceProfiles?pageSize=100&page=0&textSearch=$(urlenc "$n")" .name "$n")"
  del profile "$n" "$id" "/api/deviceProfile/$id"
done
echo "Rule chains"
for n in "${RULE_CHAINS[@]}"; do
  api GET "/api/ruleChains?pageSize=100&page=0&type=CORE&textSearch=$(urlenc "$n")"
  id="$(jq -r --arg n "$n" '.data[] | select(.name == $n and (.root | not)) | .id.id' <<<"$BODY" | head -1)"
  del rulechain "$n" "$id" "/api/ruleChain/$id"
done
echo "Customer users"
for cu in "${CUSTOMER_USERS[@]}"; do
  c="${cu%%|*}"; e="${cu#*|}"; id=""
  api GET "/api/tenant/customers?customerTitle=$(urlenc "$c")"
  if [[ "$HTTP" == 200 ]]; then
    cid="$(jq -r .id.id <<<"$BODY")"
    id="$(find_id "/api/customer/$cid/users?pageSize=100&page=0&textSearch=$(urlenc "$e")" .email "$e")"
  fi
  del user "$e" "$id" "/api/user/$id"
done
echo "Customers"
for n in "${CUSTOMERS[@]}"; do
  api GET "/api/tenant/customers?customerTitle=$(urlenc "$n")"; id=""; [[ "$HTTP" == 200 ]] && id="$(jq -r .id.id <<<"$BODY")"
  del customer "$n" "$id" "/api/customer/$id"
done
echo "Deleted: $DELETED"
