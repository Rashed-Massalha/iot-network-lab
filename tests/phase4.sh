#!/usr/bin/env bash
# Phase 4 tests: sensors send telemetry, ThingsBoard devices/dashboards, failover with data.
#   (1. earlier phases: run by tests/run_all.sh before this file)
#   2. provisioning is idempotent (scripts/provision_tb.sh reports 0 changes); dashboards
#      resolve to existing devices and keys (tests/check_dashboards.py)
#   3. all 18 devices active, every key newer than 15 s
#   4. every value of the last 10 min inside sensors/ranges.conf
#   5. exactly one MQTT connection per sensor; capture on r-cloud eth3 shows MQTT from
#      all 18 sensor addresses (10.1-3.x)
#   6. inject hook: value read back exactly once, normal readings continue, file deleted
#   7. failover with live data (gaps from REST timeseries, reconnects from docker logs):
#        F1  L2 down 30 s (Factory reroutes)       F2  L6 down 30 s (Home via L5)
#        F3a L1 down 15 s (Home cut off)           F3b L1 down 90 s
#        F4  ThingsBoard restart + attach script   K   /tmp/pause 60 s: does 'active' flip?
#   8. token files are git-ignored and appear nowhere in git or in host `ps`
#   9. resources
#
# Needs: ThingsBoard up, scripts/provision_tb.sh run, lab deployed, attach script run.
# Usage: tests/phase4.sh                 (~12 min, restarts ThingsBoard once)
#        FAILOVER=0 tests/phase4.sh      (skip test 7, ~1 min)
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_env
cd "$PROJECT_DIR"

TB=thingsboard
TB_IP=10.100.0.10
NETSHOOT=nicolaka/netshoot:v0.17
Q="python3 tests/tb_query.py"
c() { echo "clab-iot-$1"; }
ms() { date +%s%3N; }
iso() { date -u -d "@$(( $1 / 1000 ))" +%Y-%m-%dT%H:%M:%SZ; }
mapfile -t DEVS < <(awk '!/^[[:space:]]*#/ && NF {print $1}' sensors/devices.conf)
HOME_DEVS=(); FACTORY_DEVS=(); FARM_DEVS=()
for d in "${DEVS[@]}"; do case $d in home-*) HOME_DEVS+=("$d");; factory-*) FACTORY_DEVS+=("$d");; farm-*) FARM_DEVS+=("$d");; esac; done
F_TABLE=()   # rows for the F1-F4 summary

# reconnects DEVICE SINCE_MS -> "outer inner": new mosquitto_pub processes / new TCP connections
reconnects() {
  local log; log="$(docker logs --since "$(iso "$2")" "$(c "$1")" 2>&1)"
  echo "$(grep -c 'connect attempt' <<<"$log") $(grep -c 'MQTT connection up' <<<"$log")"
}
# site_stats START END DEV... -> "maxgap_max readings_min burst_max" over the devices
site_stats() {
  local s=$1 e=$2; shift 2
  $Q gaps "$s" "$e" "$@" | awk '{for(i=2;i<=NF;i++){split($i,a,"="); v[a[1]]=a[2]}
      if (v["maxgap"]+0 > g) g = v["maxgap"]+0; if (r == "" || v["readings"]+0 < r) r = v["readings"]+0
      if (v["burst"]+0 > b) b = v["burst"]+0} END {printf "%.1f %d %d", g, r, b}'
}
sum_reconnects() {  # SINCE DEV... -> "outer inner" totals
  local s=$1 d o i to=0 ti=0; shift
  for d in "$@"; do read -r o i <<<"$(reconnects "$d" "$s")"; to=$((to+o)); ti=$((ti+i)); done
  echo "$to $ti"
}
link() {  # link NODE IF up|down
  docker exec "$(c "$1")" ip link set "$2" "$3"
}
wait_fresh() {  # wait until all 18 are fresh again (max $1 s)
  local i; for ((i=0; i<$1; i+=5)); do $Q fresh 12 >/dev/null 2>&1 && return 0; sleep 5; done; return 1
}

# ---------------------------------------------------------------------------
test_provisioning() {
  section "2. Provisioning idempotent, dashboards resolve"
  local out; out="$(scripts/provision_tb.sh 2>&1)"
  grep -q '^Done: 0 changes\.$' <<<"$out" \
    && pass "scripts/provision_tb.sh: $(grep -c '^  ok ' <<<"$out") items already as wanted, 0 changes" \
    || fail "scripts/provision_tb.sh changed something on a repeat run: $(grep -vE '^  ok |^\[' <<<"$out" | head -5 | xargs)"
  out="$(python3 tests/check_dashboards.py 2>&1)" \
    && pass "4 dashboards: every widget type, alias and data key resolves" || fail "dashboards: $out"
  sed 's/^/    /' <<<"$out"
}

test_fresh() {
  section "3. All 18 devices active, every key newer than 15 s"
  local out; out="$($Q fresh 15 2>&1)" \
    && pass "18 of 18 devices active=true, oldest key $(awk '{split($3,a,"="); sub("s","",a[2]); if (a[2]+0>m) m=a[2]+0} END {print m}' <<<"$out") s old" \
    || fail "$(grep BAD <<<"$out")"
}

test_ranges() {
  section "4. Every value of the last 10 min is in range (sensors/ranges.conf)"
  local out; out="$($Q ranges 600 2>&1)" && pass "$(tail -1 <<<"$out")" || fail "$(tail -1 <<<"$out")"
}

test_connections() {
  section "5. One MQTT connection per sensor; MQTT from all sensor addresses on r-cloud eth3"
  local d n bad=()
  for d in "${DEVS[@]}"; do
    n="$(docker exec "$(c "$d")" netstat -tn 2>/dev/null | awk -v p=":1883$" '$6 == "ESTABLISHED" && $5 ~ p' | wc -l)"
    [[ "$n" == 1 ]] || bad+=("$d($n)")
  done
  [[ ${#bad[@]} -eq 0 ]] && pass "18 of 18 sensors: exactly 1 ESTABLISHED connection to $TB_IP:1883" \
                         || fail "sensors without exactly one MQTT connection: ${bad[*]}"
  local cap; cap="$(timeout 14 docker run --rm --network "container:$(c r-cloud)" "$NETSHOOT" \
                     tcpdump -i eth3 -nn -l "tcp dst port 1883 and greater 60" 2>/dev/null)"
  local srcs; srcs="$(grep -oE ' 10\.[123]\.[0-9]+\.[0-9]+\.[0-9]+ > 10\.100\.0\.10\.1883' <<<"$cap" \
                       | awk '{split($1,a,"."); print a[1]"."a[2]"."a[3]"."a[4]}' | sort -u)"
  local cnt; cnt="$(grep -c . <<<"$srcs")"
  [[ "$cnt" == 18 ]] \
    && pass "capture on r-cloud eth3 (12 s): MQTT packets to $TB_IP:1883 from 18 sensor addresses ($(grep -c '^10\.1\.' <<<"$srcs") x 10.1, $(grep -c '^10\.2\.' <<<"$srcs") x 10.2, $(grep -c '^10\.3\.' <<<"$srcs") x 10.3)" \
    || fail "capture: MQTT from $cnt sensor addresses: $(xargs <<<"$srcs")"
}

test_inject() {
  section "6. Inject hook (/tmp/inject.json)"
  # 25.55 is inside the range but has 2 decimals; normal readings have 1, so it is unique.
  local d=home-temperature val=25.55 s; s="$(ms)"
  docker exec "$(c $d)" sh -c "echo '{\"temperature\": $val}' > /tmp/inject.tmp && mv /tmp/inject.tmp /tmp/inject.json"
  sleep 16
  local pts; pts="$($Q points $d temperature "$s" "$(ms)")"
  local hits; hits="$(awk -v v=$val '$2 == v' <<<"$pts" | wc -l)"
  local after; after="$(awk -v v=$val 'f {n++} $2 == v {f=1} END {print n+0}' <<<"$pts")"
  [[ "$hits" == 1 ]] && pass "$d: injected $val read back exactly once via REST" || fail "$d: injected value found $hits times"
  [[ "$after" -ge 2 ]] && pass "$d: $after normal readings after it ($(awk -v v=$val 'f {printf "%s ", $2} $2 == v {f=1}' <<<"$pts"))" \
                       || fail "$d: only $after readings after the injected one"
  docker exec "$(c $d)" test ! -e /tmp/inject.json && pass "$d: /tmp/inject.json deleted after sending" \
                                                    || fail "$d: /tmp/inject.json still there"
  docker logs --since "$(iso "$s")" "$(c $d)" 2>&1 | grep -q 'inject: sending' \
    && pass "$d: log line 'inject: sending /tmp/inject.json once'" || fail "$d: no inject log line"
}

# ---------------------------------------------------------------------------
# One link outage with live data. Window for gaps: 10 s before the cut .. 30 s after restore.
outage() {  # NAME NODE IF SECONDS
  local name=$1 node=$2 ifc=$3 secs=$4 s r e
  s="$(ms)"; link "$node" "$ifc" down; sleep "$secs"; link "$node" "$ifc" up; r="$(ms)"
  sleep 30; e="$(ms)"
  O_S=$s; O_R=$r; O_E=$e
  O_HOME="$(site_stats $((s-10000)) "$e" "${HOME_DEVS[@]}")"
  O_FACTORY="$(site_stats $((s-10000)) "$e" "${FACTORY_DEVS[@]}")"
  O_FARM="$(site_stats $((s-10000)) "$e" "${FARM_DEVS[@]}")"
  O_RC_HOME="$(sum_reconnects "$s" "${HOME_DEVS[@]}")"
  O_RC_FACTORY="$(sum_reconnects "$s" "${FACTORY_DEVS[@]}")"
  O_RC_FARM="$(sum_reconnects "$s" "${FARM_DEVS[@]}")"
  printf '    %-26s  largest gap  readings(min)  burst   new pub / new TCP conn\n' "$name"
  printf '    Home    (6 sensors)          %5s s     %5s        %3s     %s\n' $O_HOME "$O_RC_HOME"
  printf '    Factory (6 sensors)          %5s s     %5s        %3s     %s\n' $O_FACTORY "$O_RC_FACTORY"
  printf '    Farm    (6 sensors)          %5s s     %5s        %3s     %s\n' $O_FARM "$O_RC_FARM"
}
gap_of() { awk '{print $1}' <<<"$1"; }
le() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a<=b)}'; }

test_f1_f2() {
  local name node ifc site
  for spec in "F1 L2 down 30 s|r-factory|eth1" "F2 L6 down 30 s|r-isp1|eth4"; do
    IFS='|' read -r name node ifc <<<"$spec"
    section "7. $name ($node $ifc)"
    outage "$name" "$node" "$ifc" 30
    local g; g="$(printf '%s\n' "$(gap_of "$O_HOME")" "$(gap_of "$O_FACTORY")" "$(gap_of "$O_FARM")" | sort -n | tail -1)"
    le "$g" 7 && pass "$name: largest gap of all 18 sensors ${g} s (reading interval 5 s; limit 7 s)" \
              || fail "$name: largest gap ${g} s > 7 s"
    [[ "$O_RC_HOME $O_RC_FACTORY $O_RC_FARM" == "0 0 0 0 0 0" ]] \
      && pass "$name: 0 reconnects (no new mosquitto_pub, no new TCP connection)" \
      || fail "$name: reconnects home/factory/farm: $O_RC_HOME / $O_RC_FACTORY / $O_RC_FARM"
    F_TABLE+=("$name|$(gap_of "$O_HOME") / $(gap_of "$O_FACTORY") / $(gap_of "$O_FARM") s|${O_RC_HOME// //} ${O_RC_FACTORY// //} ${O_RC_FARM// //}|-")
  done
}

test_f3() {  # F3a (15 s) and F3b (90 s): Home is cut off completely
  local secs name
  for secs in 15 90; do
    [[ $secs == 15 ]] && name="F3a L1 down 15 s" || name="F3b L1 down 90 s"
    section "7. $name (r-home eth1; Home has no other uplink)"
    # Capture home-temperature's MQTT traffic where it enters the cloud subnet. After the
    # restore: every PUBACK from ThingsBoard is 4 bytes, so PUBACK bytes / 4 = messages
    # ThingsBoard accepted (minus 1 CONNACK, also 4 bytes, if a new connection was opened).
    docker run -d --rm --name p4-cap --network "container:$(c r-cloud)" "$NETSHOOT" \
      tcpdump -i eth3 -nn -tt -l "host 10.1.10.11 and tcp port 1883" >/dev/null 2>&1
    sleep 2
    local log_s; log_s="$(ms)"
    outage "$name" r-home eth1 "$secs"
    local cap; cap="$(docker logs p4-cap 2>&1)"; docker stop p4-cap >/dev/null 2>&1
    # window: 1 s from ThingsBoard's first reply carrying data (PUBACK or CONNACK) after the restore
    local m; m="$(awk -v r=$O_R '
        $1*1000 <= r {next}
        / 10\.1\.10\.11\.[0-9]+ > .* \[S\]/ {syn++}
        / 10\.100\.0\.10\.1883 > .*length [1-9]/ { match($0, /length [0-9]+/); n = substr($0, RSTART+7, RLENGTH-7) + 0
                         if (!t0) t0 = $1
                         if ($1 - t0 <= 1.0) ack += n }
        END { printf "%.3f %d %d", t0, syn+0, ack/4 - (syn ? 1 : 0) }' <<<"$cap")"
    local t0 syn delivered; read -r t0 syn delivered <<<"$m"
    local t0ms; t0ms="$(awk -v t=$t0 'BEGIN{printf "%d", t*1000}')"
    local stored; stored="$($Q points home-temperature temperature $((t0ms - 500)) $((t0ms + 1500)) | wc -l)"
    local hg hr hb; read -r hg hr hb <<<"$O_HOME"
    local first; first="$($Q arrivals "$O_R" "${HOME_DEVS[@]}" | awk -v r=$O_R '$2 != "none" {d = ($2 - r)/1000; if (d > m) m = d} END {printf "%.1f", m}')"
    local resume; resume="$(awk -v t=$t0ms -v r=$O_R 'BEGIN{printf "%.1f", (t - r)/1000}')"
    local ho hi; read -r ho hi <<<"$O_RC_HOME"
    local lines; lines="$(docker logs --since "$(iso "$log_s")" "$(c home-temperature)" 2>&1 | sed 's/^/      /')"
    echo "    home-temperature: traffic resumed ${resume} s after the restore; new TCP connection: $([[ $syn -gt 0 ]] && echo yes || echo no)"
    echo "    home-temperature: ThingsBoard acknowledged $delivered PUBLISH in the first second (PUBACKs); stored readings in that second: $stored"
    echo "    home-temperature log during the test:"; echo "${lines:-      (no lines)}"
    echo "    Home reconnects (6 sensors): $ho new mosquitto_pub processes, $hi new TCP connections"
    le "$(gap_of "$O_FACTORY")" 7 && le "$(gap_of "$O_FARM")" 7 && [[ "$O_RC_FACTORY $O_RC_FARM" == "0 0 0 0" ]] \
      && pass "$name: Factory and Farm unaffected (largest gap $(gap_of "$O_FACTORY") / $(gap_of "$O_FARM") s, 0 reconnects)" \
      || fail "$name: Factory/Farm gaps $(gap_of "$O_FACTORY") / $(gap_of "$O_FARM") s, reconnects $O_RC_FACTORY / $O_RC_FARM"
    le "$secs" "$hg" && pass "$name: Home gap ${hg} s >= outage ${secs} s" \
                     || fail "$name: Home gap ${hg} s shorter than the outage ${secs} s"
    le "$first" 15 && pass "$name: all 6 Home sensors sending again within ${first} s of the restore (limit 15 s)" \
                   || fail "$name: Home sensors back only after ${first} s"
    pass "$name recorded: Home gap $hg s; burst: $delivered acknowledged, $stored stored; reconnects pub/TCP $ho/$hi"
    F_TABLE+=("$name|$hg / $(gap_of "$O_FACTORY") / $(gap_of "$O_FARM") s|${O_RC_HOME// //} ${O_RC_FACTORY// //} ${O_RC_FARM// //}|Home back ${first} s after restore; burst $delivered acked, $stored stored")
  done
}

test_f4() {
  section "7. F4 ThingsBoard restart + lab/attach-thingsboard.sh"
  local s r a e i
  s="$(ms)"
  docker restart "$TB" >/dev/null
  r="$(ms)"
  for ((i=0; i<90; i++)); do  # HTTP up
    [[ "$(curl -s -o /dev/null -w '%{http_code}' "$TB_URL/login")" == 200 ]] && break; sleep 2
  done
  lab/attach-thingsboard.sh >/dev/null 2>&1 && pass "F4: ThingsBoard up after $(( ($(ms) - s) / 1000 )) s, attach script OK" \
                                            || fail "F4: attach script failed"
  a="$(ms)"
  # wait until every device has a reading newer than the attach
  local back="" t
  for ((i=0; i<36; i++)); do
    back="$($Q arrivals "$a")"; grep -q none <<<"$back" || break; sleep 5
  done
  e="$(ms)"
  local n; n="$(grep -vc none <<<"$back")"
  local first last
  first="$(awk '$2 != "none" {print $2}' <<<"$back" | sort -n | head -1)"
  last="$(awk '$2 != "none" {print $2}' <<<"$back" | sort -n | tail -1)"
  [[ "$n" == 18 ]] && pass "F4: 18 of 18 sending again $(( (last - a) / 1000 )) s after the attach ($(( (last - s) / 1000 )) s after the restart command)" \
                   || fail "F4: only $n of 18 sending again"
  echo "    first reading after attach (s after attach), per device:"
  awk -v a=$a '$2 != "none" {printf "      %-20s +%.1f s\n", $1, ($2 - a)/1000}' <<<"$back" | sort -k2 -t+ -n
  # spread of the reconnects: mosquitto_pub retry delays and connection times from the logs
  local delays; delays="$(for d in "${DEVS[@]}"; do docker logs --since "$(iso "$s")" "$(c "$d")" 2>&1 | grep -o 'retry in [0-9.]*s' | grep -o '[0-9.]*'; done)"
  local nd; nd="$(grep -c . <<<"$delays")"
  local outer inner; read -r outer inner <<<"$(sum_reconnects "$s" "${DEVS[@]}")"
  echo "    during the restart: $outer new mosquitto_pub processes, $inner new TCP connections;"
  echo "    retry delays logged: $nd, min $(sort -n <<<"$delays" | head -1) s, max $(sort -n <<<"$delays" | tail -1) s, mean $(awk '{s+=$1} END {if (NR) printf "%.1f", s/NR}' <<<"$delays") s"
  echo "    first readings spread over $(( (last - first) / 1000 )) s ($(iso "$first") .. $(iso "$last"))"
  local ups; ups="$(for d in "${DEVS[@]}"; do docker logs --since "$(iso "$a")" "$(c "$d")" 2>&1 | grep 'MQTT connection up' | head -1 | cut -c12-19; done | sort)"
  echo "    'MQTT connection up' after the attach (UTC, per sensor): $(uniq -c <<<"$ups" | awk '{printf "%s x%s  ", $2, $1}')"
  if [[ "$nd" -ge 18 ]] && awk 'NR==1 {mn=$1; mx=$1} {if ($1<mn) mn=$1; if ($1>mx) mx=$1} END {exit !(mn >= 2 && mx <= 5 && mx - mn >= 1)}' <<<"$delays"; then
    pass "F4: every reconnect went through the restart loop: $nd retry delays, random between 2 and 5 s"
  else
    fail "F4: retry delays not spread as expected (n=$nd)"
  fi
  local span; span="$(awk -F: 'NF == 3 {t = $1*3600 + $2*60 + $3; if (mn == "" || t < mn) mn = t; if (t > mx) mx = t} END {print mx - mn}' <<<"$ups")"
  [[ "$(grep -c . <<<"$ups")" == 18 && "$span" -ge 2 ]] \
    && pass "F4: the 18 sensors opened their new connections spread over ${span} s (not in lock-step)" \
    || fail "F4: new connections spread over ${span:-?} s ($(grep -c . <<<"$ups") of 18 logged)"
  local tbc; tbc="$($Q attr lastConnectTime | awk -v a=$a '$2+0 > a {print $2}' | sort -n)"
  echo "    ThingsBoard processed the CONNECTs (lastConnectTime) within $(awk 'NR==1 {f=$1} {l=$1} END {printf "%.2f", (l-f)/1000}' <<<"$tbc") s:" \
       "it accepts TCP connections before it can authenticate devices, then handles the waiting ones together"
  F_TABLE+=("F4 ThingsBoard restart|all 18: back $(( (last - a) / 1000 )) s after attach|$outer pub / $inner TCP (18 sensors)|restart->HTTP up $(( (a - s) / 1000 )) s; arrivals spread $(( (last - first) / 1000 )) s")
}

test_keepalive() {
  section "7. K: /tmp/pause for 60 s on home-humidity (inactivityTimeout 30 s, keepalive 30 s)"
  local d=home-humidity s i states="" st t
  s="$(ms)"
  docker exec "$(c $d)" touch /tmp/pause
  for ((i=0; i<=70; i+=5)); do
    st="$($Q active $d)"; states+="${i}s:$st "; sleep 5
  done
  docker exec "$(c $d)" rm -f /tmp/pause
  sleep 8
  local after; after="$($Q active $d)"
  local conns; conns="$(docker exec "$(c $d)" netstat -tn | awk '$6 == "ESTABLISHED" && $5 ~ /:1883$/' | wc -l)"
  echo "    active over time (after touching /tmp/pause): $states"
  echo "    8 s after removing /tmp/pause: active=$after, MQTT connections=$conns"
  local gap; gap="$($Q gaps "$s" "$(ms)" $d | grep -o 'maxgap=[0-9.]*' | cut -d= -f2)"
  if grep -q ':false' <<<"$states"; then
    KEEPALIVE_ANSWER="ThingsBoard marked $d INACTIVE during the pause (keepalive pings do not count as activity here)"
  else
    KEEPALIVE_ANSWER="$d stayed ACTIVE for the whole 60 s pause: MQTT keepalive pings (PINGREQ every 30 s) count as activity"
  fi
  pass "K recorded: $KEEPALIVE_ANSWER; data gap ${gap} s; connection kept ($conns)"
  [[ "$after" == true && "$conns" == 1 ]] && pass "K: after removing /tmp/pause: active, same single connection" \
                                          || fail "K: after pause: active=$after connections=$conns"
  F_TABLE+=("K pause 60 s|$d gap $gap s|0 (connection kept)|$KEEPALIVE_ANSWER")
}

test_failover() {
  test_f1_f2
  test_f3
  test_keepalive
  test_f4
  wait_fresh 60 && pass "after the failover tests: all 18 devices active and fresh again" \
                || fail "after the failover tests: not all devices fresh"
  section "7. Summary F1-F4 (gaps Home / Factory / Farm; reconnects 'new pub+new TCP' per site)"
  local row
  for row in "${F_TABLE[@]}"; do IFS='|' read -r a b c2 d <<<"$row"; printf '    %-24s | %-32s | %-28s | %s\n' "$a" "$b" "$c2" "$d"; done
}

# ---------------------------------------------------------------------------
test_tokens() {
  section "8. Token files git-ignored, in no tracked file, not visible in host ps"
  local n; n="$(find sensors/tokens -name '*.token' | wc -l)"
  local modes; modes="$(stat -c '%a' sensors/tokens/*.token | sort -u | xargs)"
  [[ "$n" == 18 && "$modes" == 600 ]] && pass "18 token files, mode 600" || fail "$n token files, modes '$modes'"
  [[ -z "$(git ls-files sensors/tokens)" ]] && pass "git ls-files sensors/tokens: nothing tracked" || fail "token files tracked by git"
  [[ "$(git status --porcelain --ignored sensors/tokens)" == "!! sensors/tokens/" ]] \
    && pass "git status: sensors/tokens/ is ignored ('!!')" || fail "git status: $(git status --porcelain --ignored sensors/tokens | head -3)"
  local pat; pat="$(mktemp)"; cat sensors/tokens/*.token > "$pat"
  if git grep -q -F -f "$pat" -- . 2>/dev/null || git log -p --all | grep -q -F -f "$pat"; then
    fail "a device token appears in a tracked file or in the git history"
  else
    pass "no device token in any tracked file or anywhere in the git history"
  fi
  if ps -eo args | grep -q -F -f "$pat"; then fail "a device token is visible in host ps"
  else pass "no device token in host process list (ps -eo args): tokens are read from a config file"; fi
  rm -f "$pat"
}

test_resources() {
  section "9. Resources (Phase 3: used 1.9 GiB, available 1.9 GiB; ThingsBoard ~924 MiB)"
  free -h | sed 's/^/    /'
  local i cpu=""
  for i in 1 2 3 4 5; do
    cpu+="$(docker stats --no-stream --format '{{.CPUPerc}}' "$TB" | tr -d '%') "; sleep 1
  done
  echo "    ThingsBoard CPU (5 samples): $cpu  mean $(awk '{for(i=1;i<=NF;i++) s+=$i} END {printf "%.1f", s/NF}' <<<"$cpu") %"
  docker stats --no-stream --format '{{.Name}} {{.CPUPerc}} {{.MemUsage}}' | awk '
    /clab-iot-(home|factory|farm)-/ {n++; split($3,m,"MiB"); s += m[1]; next}
    {print "    " $0}
    END {printf "    18 sensors: total %.1f MiB (mean %.2f MiB each)\n", s, s/n}'
  pass "resources recorded"
}

test_provisioning
test_fresh
test_ranges
test_connections
test_inject
if [[ "${FAILOVER:-1}" == 1 ]]; then test_failover; else section "7. Failover skipped (FAILOVER=0)"; fi
test_tokens
test_resources

summary "Phase 4"
