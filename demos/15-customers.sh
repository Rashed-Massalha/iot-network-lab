#!/usr/bin/env bash
# Demo 15, tb-customers: who sees what in ThingsBoard.
#   BEFORE: the 18 devices belong to the tenant only. The one account that sees anything (the
#     tenant administrator) sees all three sites, the overview, and every device's credentials;
#     the Home customer user sees nothing.
#   AFTER: home-user@lab.local sees exactly the 6 Home devices and the Home dashboard; through
#     the REST API a Factory device, the overview dashboard and any credential change are denied.
# Usage: demos/15-customers.sh [--quiet]
. "$(dirname "$0")/lib.sh"
. "$PROJECT_DIR/demos/lib7.sh"          # after lib.sh (it sets PROJECT_DIR and cd's there)
title "customers: each site sees only its own devices"
U="$(site_user Home)"; PWV="$(site_pw_var Home)"
FD=factory-gas-leak; HD=home-lights
dash_id() { tb_api GET "/api/tenant/dashboards?pageSize=100&page=0&textSearch=$(jq -rn --arg v "$1" '$v|@uri')" | jq -r --arg t "$1" '.data[] | select(.title == $t) | .id.id'; }
# as_user GET PATH -> body (HTTP code on failure)
user_dev_names() {  # devices the user can list
  local cid; cid="$(curl -s "$TB_URL/api/auth/user" -H "X-Authorization: Bearer $UJWT" | jq -r .customerId.id)"
  curl -s "$TB_URL/api/customer/$cid/devices?pageSize=100&page=0" -H "X-Authorization: Bearer $UJWT" | jq -r '.data[].name' | sort | xargs
}
user_dash_titles() {
  local cid; cid="$(curl -s "$TB_URL/api/auth/user" -H "X-Authorization: Bearer $UJWT" | jq -r .customerId.id)"
  curl -s "$TB_URL/api/customer/$cid/dashboards?pageSize=100&page=0" -H "X-Authorization: Bearer $UJWT" | jq -r '.data[].title' | xargs
}
FID="$(dev_id $FD)"; HID="$(dev_id $HD)"; OV="$(dash_id "IoT lab - Overview")"
cred_change_code() {  # tries to set HD's credentials to its own current value (changes nothing if allowed)
  local body; body="$(tb_api GET "/api/device/$HID/credentials")"
  curl -s -o /dev/null -w '%{http_code}' -X POST "$TB_URL/api/device/credentials" -H "X-Authorization: Bearer $1" \
       -H 'Content-Type: application/json' --data-binary @- <<<"$body"
}

say "Without customers every device belongs to the tenant: one account sees and controls everything."
need tb-customers=off
n="$(tb_api GET "/api/tenant/devices?pageSize=100&page=0" | jq '[.data[] | select(.name | test("^(home|factory|farm)-"))] | length')"
echo "tenant administrator: $n lab devices, overview dashboard HTTP $(tb_code GET /api/dashboard/$OV), credential change HTTP $(cred_change_code "$TB_JWT")" | show
[[ $n == 18 ]] && pass "BEFORE: the tenant account sees all 18 devices of all three sites" || fail "BEFORE: tenant sees $n devices"
UJWT="$(tb_user_login "$U" "$PWV")" || { fail "cannot log in as $U"; exit 1; }
names="$(user_dev_names)"
echo "$U: devices: '${names}'" | show
[[ -z "$names" ]] && pass "BEFORE: $U sees no device (nothing assigned to Home)" || fail "BEFORE: $U sees: $names"

say "Customers Home, Factory and Farm: each gets its site's 6 devices, the site asset and the site dashboard, and its own user."
need tb-customers=on
UJWT="$(tb_user_login "$U" "$PWV")" || { fail "cannot log in as $U"; exit 1; }
names="$(user_dev_names)"; want="$(site_devices Home | sort | xargs)"
echo "$U: devices: $names" | show
[[ "$names" == "$want" ]] && pass "AFTER: $U sees exactly the 6 Home devices" || fail "AFTER: $U sees '$names'"
titles="$(user_dash_titles)"; echo "$U: dashboards: $titles" | show
[[ "$titles" == "IoT lab - Home" ]] && pass "AFTER: $U's only dashboard is 'IoT lab - Home'" || fail "AFTER: dashboards '$titles'"
code="$(tb_code GET /api/device/$HID "$UJWT")"
[[ $code == 200 ]] && pass "AFTER: reading a Home device works (HTTP $code)" || fail "AFTER: reading $HD gives HTTP $code"
code="$(tb_code GET /api/device/$FID "$UJWT")"
[[ $code == 403 ]] && pass "AFTER: a Factory device ($FD) is denied (HTTP $code)" || fail "AFTER: $FD gives HTTP $code"
code="$(tb_code GET "/api/plugins/telemetry/DEVICE/$FID/values/timeseries?keys=gas" "$UJWT")"
[[ $code == 403 ]] && pass "AFTER: the Factory device's telemetry is denied (HTTP $code)" || fail "AFTER: $FD telemetry gives HTTP $code"
code="$(tb_code GET /api/dashboard/$OV "$UJWT")"
[[ $code == 403 ]] && pass "AFTER: the overview dashboard is denied (HTTP $code)" || fail "AFTER: overview gives HTTP $code"
code="$(cred_change_code "$UJWT")"
[[ $code == 403 ]] && pass "AFTER: changing the credentials of its own Home device is denied (HTTP $code)" || fail "AFTER: credential change gives HTTP $code"
echo "reading credentials of $HD as $U: HTTP $(tb_code GET /api/device/$HID/credentials "$UJWT")" | show
sensors_ok
