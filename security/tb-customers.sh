#!/usr/bin/env bash
# tb-customers (Phase 7, ThingsBoard): one customer per site. Each site's 6 devices, its site
# asset and its site dashboard belong to the customer "Home", "Factory" or "Farm", and one
# customer user per site (home-user@lab.local, ...) sees only those. The overview dashboard
# and test-sensor-01 stay with the tenant.
#   on:  creates what is missing (customers; users with a random password stored in .env as
#        TB_<SITE>_USER_PASSWORD, never printed), then assigns devices, asset and dashboard
#   off: unassigns them; customers and users stay, but see nothing
# Usage: security/tb-customers.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
MEASURE=tb-customers
case "${1:-}" in on|off|status) ;; *) echo "usage: security/$MEASURE.sh on|off|status" >&2; exit 2;; esac
TB_JWT="$(tb_login)" || { echo "$MEASURE: ERROR: cannot log in to ThingsBoard" >&2; exit 1; }
export TB_JWT
NULL_ID=13814000-1dd2-11b2-8080-808080808080
urlenc() { jq -rn --arg v "$1" '$v|@uri'; }

customer_id() { tb_api GET "/api/tenant/customers?customerTitle=$(urlenc "$1")" 2>/dev/null | jq -er .id.id; }
asset_json()  { tb_api GET "/api/tenant/assets?assetName=$(urlenc "$1")"; }
dash_id()     { tb_api GET "/api/tenant/dashboards?pageSize=50&page=0&textSearch=$(urlenc "IoT lab - $1")" \
                  | jq -er --arg t "IoT lab - $1" '.data[] | select(.title == $t) | .id.id'; }
# owner of every object of a site, one line each: "<kind> <name> <customerId>"
owners() {
  local s=$1 d did
  for d in $(site_devices "$s"); do echo "device $d $(tb_api GET "/api/tenant/devices?deviceName=$d" | jq -r .customerId.id)"; done
  echo "asset $s $(asset_json "$s" | jq -r .customerId.id)"
  did="$(dash_id "$s")"
  echo "dashboard $s $(tb_api GET "/api/dashboard/info/$did" | jq -r --arg c "$(customer_id "$s" || echo none)" \
      'if ([.assignedCustomers[]?.customerId.id] | index($c)) then $c else "'$NULL_ID'" end')"
}
is_on()  { local cid; cid="$(customer_id "$1")" || return 1; [[ "$(owners "$1" | awk -v c="$cid" '$3 != c' | wc -l)" == 0 ]]; }
any_on() { [[ "$(owners "$1" | awk -v n="$NULL_ID" '$3 != n' | wc -l)" -gt 0 ]]; }

# ensure_env_password VAR: random 24-character password appended to .env if VAR is missing
ensure_env_password() {
  local v=$1
  if [[ -z "${!v:-}" ]]; then
    env_new_password "$v"
  fi
}
# ensure_user EMAIL CUSTOMER_ID PASSWORD_VAR [DEFAULT_DASHBOARD_ID]
#   creates and activates a customer user with the password from .env (stdin only)
ensure_user() {
  local email=$1 cid=$2 pv=$3 dd=${4:-} uid link tok
  uid="$(tb_api GET "/api/customer/$cid/users?pageSize=100&page=0&textSearch=$(urlenc "$email")" \
           | jq -r --arg e "$email" '.data[] | select(.email == $e) | .id.id')"
  [[ -n "$uid" ]] && return 0
  ensure_env_password "$pv"
  uid="$(jq -n --arg e "$email" --arg c "$cid" --arg d "$dd" \
          '{email: $e, authority: "CUSTOMER_USER", customerId: {entityType: "CUSTOMER", id: $c},
            firstName: ($e | split("@")[0]), additionalInfo: (if $d == "" then {} else {defaultDashboardId: $d, defaultDashboardFullscreen: false} end)}' \
         | tb_api POST "/api/user?sendActivationMail=false" | jq -er .id.id)" || return 1
  link="$(tb_api GET "/api/user/$uid/activationLink")" || return 1
  tok="$(grep -o 'activateToken=[^"&]*' <<<"$link" | head -1 | cut -d= -f2)"
  [[ -n "$tok" ]] || { echo "no activation token for $email" >&2; return 1; }
  JQ_P="${!pv}" jq -n --arg t "$tok" '{activateToken: $t, password: env.JQ_P}' \
    | curl -fsS -X POST "$TB_URL/api/noauth/activate?sendActivationMail=false" -H 'Content-Type: application/json' -d @- >/dev/null \
    || { echo "activation of $email failed (password policy?)" >&2; return 1; }
  echo "created user $email (password in .env: $pv)" >&2
}

turn_on() {
  local s=$1 cid did d aid
  cid="$(customer_id "$s")" || cid="$(jq -n --arg t "$s" '{title: $t}' | tb_api POST /api/customer | jq -er .id.id)" || return 1
  did="$(dash_id "$s")" || return 1
  ensure_user "$(site_user "$s")" "$cid" "$(site_pw_var "$s")" "$did" || return 1
  for d in $(site_devices "$s"); do
    tb_api POST "/api/customer/$cid/device/$(tb_device_id "$d")" </dev/null >/dev/null || return 1
  done
  aid="$(asset_json "$s" | jq -er .id.id)" || return 1
  tb_api POST "/api/customer/$cid/asset/$aid" </dev/null >/dev/null || return 1
  tb_api POST "/api/customer/$cid/dashboard/$did" </dev/null >/dev/null || return 1
}
turn_off() {
  local s=$1 cid d id
  for d in $(site_devices "$s"); do
    id="$(tb_api GET "/api/tenant/devices?deviceName=$d" | jq -r 'select(.customerId.id != "'$NULL_ID'") | .id.id')"
    [[ -z "$id" ]] || tb_api DELETE "/api/customer/device/$id" </dev/null >/dev/null || return 1
  done
  id="$(asset_json "$s" | jq -r 'select(.customerId.id != "'$NULL_ID'") | .id.id')"
  [[ -z "$id" ]] || tb_api DELETE "/api/customer/asset/$id" </dev/null >/dev/null || return 1
  if cid="$(customer_id "$s")"; then
    id="$(dash_id "$s")"
    tb_api GET "/api/dashboard/info/$id" | jq -e --arg c "$cid" '[.assignedCustomers[]?.customerId.id] | index($c)' >/dev/null \
      && { tb_api DELETE "/api/customer/$cid/dashboard/$id" </dev/null >/dev/null || return 1; }
  fi
  return 0
}

# users are created one after the other (each may append to .env), so no parallel "on"
if [[ $1 == on ]]; then
  todo=""; for s in $SITES; do is_on "$s" || todo+=" $s"; done
  [[ -z "$todo" ]] && { echo "$MEASURE: on (no change)"; exit 0; }
  for s in $todo; do turn_on "$s" || { echo "$MEASURE: ERROR while switching on: $s" >&2; exit 1; }; done
  echo "$MEASURE: on (changed:$todo)"
elif [[ $1 == off ]]; then run_toggle off any_on turn_on turn_off $SITES
else run_toggle status is_on turn_on turn_off $SITES; fi
