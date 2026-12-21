#!/usr/bin/env bash
# Phase 7 tests: ThingsBoard application layer (tb-customers, tb-rate-limits, tb-alarms,
# login-lockout) and port-isolation, with every measure of Phases 5-7 on.
#   1. earlier phases: run by tests/run_all.sh before this file (0-4 open, 5 and 6 with the
#      later measures off)
#   2. idempotency: every Phase 7 toggle on/off twice ("no change"), provisioning scripts again
#   3. ALL ON: 18 sensors fresh, no gaps, NO alarm raised during 10 min (with test 5 inside)
#   4. failover F1-F3 and F4 with everything on (tests/phase4.sh): backlog not rejected by the
#      rate limits; "Device offline" for the 6 Home devices during F3b, cleared after; the
#      alarms seen during F4 recorded
#   5. customer isolation matrix through REST (3 users x 18 devices, dashboards, credentials)
#   6. Phase 7 demos 13, 15-20;  7. earlier demos 01-12 and 14 with Phases 5-7 on
#   8. redeploy + attach + apply-state;  9. resources compared with Phase 6
# Usage: tests/phase7.sh                       (~60 min; restarts ThingsBoard, redeploys the lab)
#        ONLY="matrix demos7" tests/phase7.sh   tests: idempotent all_on matrix failover demos7
#                                               demos_old redeploy resources
set -uo pipefail
. "$(dirname "$0")/../security/lib.sh"
. "$PROJECT_DIR/tests/lib.sh"
load_env

Q="python3 tests/tb_query.py"
ms() { date +%s%3N; }
le() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a<=b)}'; }
max_gap() { $Q gaps "$@" | awk '{split($2,a,"="); if (a[2]+0 > m) m = a[2]+0} END {printf "%.1f", m}'; }
wait_fresh() { local i; for ((i=0; i<$1; i+=3)); do $Q fresh 12 >/dev/null 2>&1 && return 0; sleep 3; done; return 1; }
N_MEASURES="$(wc -w <<<"$MEASURES")"
all_on() { security/all.sh on >/dev/null 2>&1; [[ "$(security/all.sh status | grep -vc ': on')" == 0 ]]; }
TB_JWT="$(tb_login)" || { echo "cannot log in to ThingsBoard" >&2; exit 1; }; export TB_JWT
declare -A DEV_ID; for d in "${SENSORS[@]}"; do DEV_ID[$d]="$(tb_device_id "$d")"; done
# alarms created after START_MS on the given devices: "device type severity status"
alarms_since() {
  local s=$1 d; shift
  for d in "$@"; do
    tb_api GET "/api/alarm/DEVICE/${DEV_ID[$d]}?searchStatus=ANY&pageSize=100&page=0&startTime=$s" \
      | jq -r --arg d "$d" --argjson s "$s" '.data[] | select(.createdTime >= $s) | "\($d) \(.type | gsub(" "; "_")) \(.severity) \(.status)"'
  done
}
run_demos() {  # NN... : runs demos/run_all.sh --quiet NN..., one PASS/FAIL per demo
  local o; o="$(demos/run_all.sh --quiet "$@" 2>&1)"; sed 's/^/  /' <<<"$o" | grep -vE '^ *$'
  local name res rest; while read -r name res rest; do
    [[ $res == PASS ]] && pass "demo $name $rest" || fail "demo $name $rest"
  done < <(sed -n '/^=== Demos ===/,$p' <<<"$o" | tail -n +2 | grep .)
}

test_idempotent() {
  section "2. Idempotency: Phase 7 toggles and provisioning scripts"
  local m o bad=""
  for m in $APP_MEASURES; do security/$m.sh on >/dev/null 2>&1; o="$(security/$m.sh on 2>&1)"; [[ "$o" == *"(no change)"* ]] || bad+="[$o] "; done
  [[ -z "$bad" ]] && pass "on twice: second run 'no change' ($APP_MEASURES)" || fail "second on: $bad"
  bad=""; for m in $APP_MEASURES; do security/$m.sh off >/dev/null 2>&1; o="$(security/$m.sh off 2>&1)"; [[ "$o" == *"(no change)"* ]] || bad+="[$o] "; done
  [[ -z "$bad" ]] && pass "off twice: second run 'no change'" || fail "second off: $bad"
  bad=""; for m in $APP_MEASURES; do o="$(security/$m.sh status)"; [[ "$o" == *": off"* ]] || bad+="[$o] "; done
  [[ -z "$bad" ]] && pass "status after off: all 5 'off' (nothing left half on)" || fail "status: $bad"
  for m in $APP_MEASURES; do security/$m.sh on >/dev/null 2>&1; done
  bad=""; for m in $APP_MEASURES; do o="$(security/$m.sh status)"; [[ "$o" == *": on"* ]] || bad+="[$o] "; done
  [[ -z "$bad" ]] && pass "on again: all 5 'on'" || fail "status: $bad"
  o="$(scripts/provision_tb.sh 2>&1)"; local rc=$?
  [[ $rc == 0 ]] && pass "scripts/provision_tb.sh again: OK ($(grep -ciE 'creat|updat|import' <<<"$o") create/update lines)" || fail "provision_tb.sh: $(tail -2 <<<"$o" | xargs)"
  grep -iE 'dashboard' <<<"$o" | sed 's/^/    /' | head -5
  o="$(scripts/tb_test_user.sh 2>&1)"; [[ "$o" == *"no change"* ]] && pass "scripts/tb_test_user.sh again: no change" || fail "tb_test_user.sh: $o"
  o="$(security/tb-alarms.sh status)"; echo "    $o"
}

test_all_on() {
  section "3. ALL ON (Phases 5-7, $N_MEASURES measures): sensors unaffected, no alarm for 10 min"
  all_on && pass "all $N_MEASURES measures on" || fail "not all on: $(security/all.sh status | grep -v ': on' | xargs)"
  wait_fresh 90; local s; s="$(ms)"
  local o; o="$($Q fresh 15 2>&1)" && pass "18 of 18 devices active, every key newer than 15 s" || fail "$(grep BAD <<<"$o" | xargs)"
  test_matrix                                   # REST only: does not disturb the sensors
  local left=$(( 600 - ($(ms) - s) / 1000 )); (( left > 0 )) && sleep "$left"
  o="$($Q fresh 15 2>&1)" && pass "after 10 min: 18 of 18 active, every key fresh" || fail "$(grep BAD <<<"$o" | xargs)"
  local g; g="$(max_gap "$s" "$(ms)" "${SENSORS[@]}")"
  le "$g" 7 && [[ "$g" != 0.0 ]] && pass "no gaps: largest gap ${g} s in 10 min (18 sensors)" || fail "largest gap ${g} s"
  local a; a="$(alarms_since "$s" "${SENSORS[@]}")"
  [[ -z "$a" ]] && pass "no alarm raised in 10 min of normal operation (41 alarm rules active)" || { fail "$(grep -c . <<<"$a") alarms in 10 min"; sed 's/^/    /' <<<"$a"; }
}

test_matrix() {
  section "5. Customer isolation matrix (REST, as each customer user)"
  [[ "$(security/tb-customers.sh status)" == *": on"* ]] || fail "tb-customers is not on"
  local site u jwt d code ok bad cid dash want
  for site in $SITES; do
    u="$(site_user "$site")"; jwt="$(tb_user_login "$u" "$(site_pw_var "$site")")" || { fail "$u cannot log in"; continue; }
    ok=0; bad=""
    for d in "${SENSORS[@]}"; do
      code="$(tb_code GET "/api/device/${DEV_ID[$d]}" "$jwt")"
      if [[ "$(awk -v d="$d" '$1 == d {print $2}' sensors/devices.conf)" == "$site" ]]; then want=200; else want=403; fi
      [[ $code == "$want" ]] && ok=$((ok + 1)) || bad+="$d:$code "
      code="$(tb_code GET "/api/plugins/telemetry/DEVICE/${DEV_ID[$d]}/values/timeseries" "$jwt")"
      [[ $code == "$want" ]] && ok=$((ok + 1)) || bad+="$d/telemetry:$code "
    done
    [[ -z "$bad" ]] && pass "$u: own 6 devices readable (device + telemetry), the other 12 denied: $ok of 36 as expected" || fail "$u: $bad"
    cid="$(curl -s "$TB_URL/api/auth/user" -H "X-Authorization: Bearer $jwt" | jq -r .customerId.id)"
    want="$(site_devices "$site" | sort | xargs)"
    d="$(curl -s "$TB_URL/api/customer/$cid/devices?pageSize=100&page=0" -H "X-Authorization: Bearer $jwt" | jq -r '.data[].name' | sort | xargs)"
    [[ "$d" == "$want" ]] && pass "$u: device list = the 6 $site devices" || fail "$u: device list '$d'"
    dash="$(curl -s "$TB_URL/api/customer/$cid/dashboards?pageSize=100&page=0" -H "X-Authorization: Bearer $jwt" | jq -r '.data[].title' | xargs)"
    [[ "$dash" == "IoT lab - $site" ]] && pass "$u: dashboard list = 'IoT lab - $site' only" || fail "$u: dashboards '$dash'"
    code="$(tb_api GET "/api/device/${DEV_ID[$(site_devices "$site" | head -1)]}/credentials" | curl -s -o /dev/null -w '%{http_code}' -X POST \
              "$TB_URL/api/device/credentials" -H "X-Authorization: Bearer $jwt" -H 'Content-Type: application/json' --data-binary @-)"
    [[ $code == 403 ]] && pass "$u: changing an own device's credentials denied (HTTP $code)" || fail "$u: credential change HTTP $code"
    code="$(tb_code GET "/api/tenant/devices?pageSize=10&page=0" "$jwt")"
    [[ $code == 403 ]] && pass "$u: tenant device list denied (HTTP $code)" || fail "$u: tenant device list HTTP $code"
  done
  local ov; ov="$(tb_api GET "/api/tenant/dashboards?pageSize=100&page=0" | jq -r '.data[] | select(.title == "IoT lab - Overview") | .id.id')"
  local cust; cust="$(tb_api GET "/api/dashboard/info/$ov" | jq -r '[.assignedCustomers[]?] | length')"
  [[ "$cust" == 0 ]] && pass "overview dashboard assigned to no customer (tenant only)" || fail "overview assigned to $cust customers"
}

test_failover() {
  section "4. Failover with everything on (tests/phase4.sh): rate limits, alarms"
  all_on || fail "not all measures on"; wait_fresh 60
  local s o rc a home=(); s="$(ms)"
  for d in "${SENSORS[@]}"; do [[ $d == home-* ]] && home+=("$d"); done
  o="$(ONLY="f1_f2 f3" tests/phase4.sh 2>&1)"; rc=$?; sed 's/^/  /' <<<"$o"
  T_PASS=$((T_PASS + $(grep -c '^  PASS' <<<"$o"))); T_FAIL=$((T_FAIL + $(grep -c '^  FAIL' <<<"$o")))
  [[ $rc == 0 ]] && pass "F1-F3 with all $N_MEASURES measures on: $(tail -1 <<<"$o")" || fail "F1-F3: $(tail -1 <<<"$o")"
  grep -q "F3b.*no Home reading lost" <<<"$o" && pass "F3b: the 90 s backlog got through the rate limits (no Home reading missing)" || fail "F3b: backlog incomplete"
  docker logs thingsboard --since "$(( ($(ms) - s) / 1000 + 5 ))s" 2>&1 | grep -ciE "rate limit" | sed 's/^/    ThingsBoard log lines mentioning rate limits during F1-F3: /'
  sleep 20
  a="$(alarms_since "$s" "${SENSORS[@]}")"; echo "    alarms during F1-F3:"; sed 's/^/      /' <<<"${a:-(none)}"
  local off; off="$(awk '$2 == "Device_offline" {print $1}' <<<"$a" | sort -u | xargs)"
  [[ "$off" == "$(printf '%s\n' "${home[@]}" | sort | xargs)" ]] && pass "F3b: 'Device offline' for exactly the 6 Home devices" || fail "F3b: 'Device offline' for: '${off}'"
  local act; act="$(awk '$4 ~ /^ACTIVE/' <<<"$a" | grep -c .)"
  [[ $act == 0 ]] && pass "F3b: all of them cleared once Home was back" || fail "$act alarms still active"
  local other; other="$(awk '$2 != "Device_offline"' <<<"$a" | grep -c .)"
  [[ $other == 0 ]] && pass "no other alarm during F1-F3 (no false anomaly or invalid-data alarm from the backlog)" || fail "$other other alarms"
  s="$(ms)"
  o="$(ONLY="f4" tests/phase4.sh 2>&1)"; rc=$?; sed 's/^/  /' <<<"$o"
  T_PASS=$((T_PASS + $(grep -c '^  PASS' <<<"$o"))); T_FAIL=$((T_FAIL + $(grep -c '^  FAIL' <<<"$o")))
  [[ $rc == 0 ]] && pass "F4 with all measures on: $(tail -1 <<<"$o")" || fail "F4: $(tail -1 <<<"$o")"
  F4_CPU="$(grep -E 'ThingsBoard CPU' <<<"$o" | sed 's/^ *//')"
  security/apply-state.sh >/dev/null 2>&1
  [[ "$(security/all.sh status | grep -vc ': on')" == 0 ]] && pass "all measures on after the ThingsBoard restart (attach + apply-state)" || fail "state: $(security/all.sh status | grep -v ': on' | xargs)"
  sleep 40
  a="$(alarms_since "$s" "${SENSORS[@]}")"
  F4_ALARMS="$(awk '{print $2, $4}' <<<"$a" | sort | uniq -c | xargs)"
  echo "    alarms during F4 (ThingsBoard restart): ${F4_ALARMS:-none}"; sed 's/^/      /' <<<"${a:-}"
  act="$(awk '$4 ~ /^ACTIVE/' <<<"$a" | grep -c .)"
  [[ $act == 0 ]] && pass "F4: no alarm left active 40 s after the restart (seen: ${F4_ALARMS:-none})" || fail "F4: $act alarms still active"
}

test_demos7() { section "6. Phase 7 demos 13, 15-20"; all_on || fail "not all on"; run_demos 13 15 16 17 18 19 20; }
test_demos_old() { section "7. Earlier demos 01-12 and 14 with Phases 5-7 on"; all_on || fail "not all on"; run_demos 01 02 03 04 05 06 07 08 09 10 11 12 14; }

test_redeploy() {
  section "8. Redeploy + attach + apply-state"
  containerlab deploy -t lab/iot.clab.yml --reconfigure >/tmp/p7-deploy.log 2>&1 && pass "lab redeployed" || fail "deploy failed: $(tail -3 /tmp/p7-deploy.log | xargs)"
  lab/attach-thingsboard.sh >/dev/null 2>&1 && pass "ThingsBoard attached" || fail "attach failed"
  local o; o="$(security/apply-state.sh 2>&1)" && pass "security/apply-state.sh: $(grep -c changed <<<"$o") measures applied" || fail "apply-state: $o"
  grep changed <<<"$o" | sed 's/^/    /'
  o="$(security/apply-state.sh --check)" && pass "state matches security/state.conf ($(grep -c '^ok' <<<"$o") of $N_MEASURES)" || fail "$(grep DIFF <<<"$o")"
  wait_fresh 120 && pass "all 18 sensors deliver again" || fail "sensors not fresh after the redeploy"
  o="$(security/port-isolation.sh status)"; [[ "$o" == *": on"* ]] && pass "port isolation back on the new switches ($o)" || fail "$o"
  sleep 40
  local a; a="$(tb_api GET "/api/alarms?searchStatus=ACTIVE&pageSize=100&page=0" | jq -r '.data[] | "\(.originatorName) \(.type)"')"
  [[ -z "$a" ]] && pass "no active alarm 40 s after the sensors are back" || { fail "active alarms: $(xargs <<<"$a")"; }
}

test_resources() {
  section "9. Resources with everything on (Phase 6: used 2.0 GiB, available 1.8 GiB; ThingsBoard 1019 MiB)"
  free -h | sed 's/^/    /'
  docker stats --no-stream --format '{{.Name}} {{.CPUPerc}} {{.MemUsage}}' | awk '
    /clab-iot-(home|factory|farm)-/ {n++; split($3,m,"MiB"); s += m[1]; next} {print "    " $0}
    END {printf "    18 sensors: total %.1f MiB\n", s}'
  echo "    ${F4_CPU:-ThingsBoard CPU during F4: run test failover first}"
  echo "    alarms during F4: ${F4_ALARMS:-run test failover first}"
  pass "resources recorded"
}

F4_CPU=""; F4_ALARMS=""
scripts/tb_test_user.sh >/dev/null 2>&1; load_env
for t in ${ONLY:-idempotent all_on failover demos7 demos_old redeploy resources}; do "test_$t"; done
summary "Phase 7${ONLY:+ (only: $ONLY)}"
