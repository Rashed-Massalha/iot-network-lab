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
#   7. failover with live data (gaps from REST timeseries, reconnects from docker
#      logs; readings carry the sensor's timestamp, so a gap means LOST readings):
#        F1  L2 down 30 s (Factory reroutes)       F2  L6 down 30 s (Home via L5)
#        F3a L1 down 15 s (Home cut off)           F3b L1 down 90 s
#        F4  ThingsBoard restart + attach script   K   /tmp/pause: does 'active' flip?
#   8. token files are git-ignored and appear nowhere in git or in host `ps`
#   9. resources
#
# Needs: ThingsBoard up, scripts/provision_tb.sh run, lab deployed, attach script run.
# Usage: tests/phase4.sh                 (~13 min, restarts ThingsBoard once)
#        FAILOVER=0 tests/phase4.sh      (skip test 7, ~1 min)
#        ONLY="f4" tests/phase4.sh       (only the named tests: provisioning fresh ranges
#                                         connections inject client_ts f1_f2 f3 keepalive f4
#                                         tokens resources)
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
# MQTT port the sensors use: 1883, or 8883 while Phase 6 mqtt-tls is on (sensors/mode/transport)
case "$(cat sensors/mode/transport 2>/dev/null)" in tls|x509) MP=8883;; *) MP=1883;; esac
# F3 "live data back" limit. TCP waits longer and longer between retransmissions during an
# outage (each wait = 2 x the previous, starting at the RTO). Plain MQTT: RTO 201 ms, measured
# 8-10 s -> limit 15 s. With TLS and/or WireGuard the round trip varies more (RTO up to 234 ms),
# so after 15 s down the next retry can come up to 2^6 x 0.234 = 15 s later, plus 2-3 s OSPF:
# measured 12-16 s -> limit 20 s (Phase 6).
F3_LIMIT=15
if [[ $MP == 8883 ]] || docker exec "$(c r-home)" ip link show wg0 >/dev/null 2>&1; then F3_LIMIT=20; fi

# reconnects DEVICE SINCE_MS -> "outer inner": new mosquitto_pub processes / new TCP connections
reconnects() {
  local log; log="$(docker logs --since "$(iso "$2")" "$(c "$1")" 2>&1)"
  echo "$(grep -c 'connect attempt' <<<"$log") $(grep -c 'MQTT connection up' <<<"$log")"
}
# site_stats START END DEV... -> "maxgap_max readings_min" over the devices
site_stats() {
  local s=$1 e=$2; shift 2
  $Q gaps "$s" "$e" "$@" | awk '{for(i=2;i<=NF;i++){split($i,a,"="); v[a[1]]=a[2]}
      if (v["maxgap"]+0 > g) g = v["maxgap"]+0; if (r == "" || v["readings"]+0 < r) r = v["readings"]+0}
      END {printf "%.1f %d", g, r}'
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
    n="$(docker exec "$(c "$d")" netstat -tn 2>/dev/null | awk -v p=":$MP$" '$6 == "ESTABLISHED" && $5 ~ p' | wc -l)"
    [[ "$n" == 1 ]] || bad+=("$d($n)")
  done
  [[ ${#bad[@]} -eq 0 ]] && pass "18 of 18 sensors: exactly 1 ESTABLISHED connection to $TB_IP:$MP" \
                         || fail "sensors without exactly one MQTT connection: ${bad[*]}"
  local cap; cap="$(timeout 14 docker run --rm --network "container:$(c r-cloud)" "$NETSHOOT" \
                     tcpdump -i eth3 -nn -l "tcp dst port $MP and greater 60" 2>/dev/null)"
  local srcs; srcs="$(grep -oE " 10\.[123]\.[0-9]+\.[0-9]+\.[0-9]+ > 10\.100\.0\.10\.$MP" <<<"$cap" \
                       | awk '{split($1,a,"."); print a[1]"."a[2]"."a[3]"."a[4]}' | sort -u)"
  local cnt; cnt="$(grep -c . <<<"$srcs")"
  [[ "$cnt" == 18 ]] \
    && pass "capture on r-cloud eth3 (12 s): MQTT packets to $TB_IP:$MP from 18 sensor addresses ($(grep -c '^10\.1\.' <<<"$srcs") x 10.1, $(grep -c '^10\.2\.' <<<"$srcs") x 10.2, $(grep -c '^10\.3\.' <<<"$srcs") x 10.3)" \
    || fail "capture: MQTT from $cnt sensor addresses: $(xargs <<<"$srcs")"
}

test_inject() {
  section "6. Inject hook (/tmp/inject.json)"
  # 25.55 is inside the range but has 2 decimals; normal readings have 1, so it is unique.
  local d=home-temperature val=25.55 s; s=$(( $(ms) - 1000 ))   # sensor timestamps are whole seconds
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

test_client_ts() {
  section "6b. Readings carry the sensor's own timestamp"
  local d=factory-flow e; e="$(ms)"
  local have want; have="$($Q points $d flow $((e - 60000)) "$e" | awk '{print $1, $2+0}')"
  [[ -n "$have" ]] && ! awk '$1 % 1000' <<<"$have" | grep -q . \
    && pass "$d: all $(grep -c . <<<"$have") timestamps of the last minute are whole seconds (sensor clock, not arrival time)" \
    || fail "$d: timestamps with milliseconds (set by ThingsBoard on arrival)"
  want="$(docker exec "$(c $d)" tail -n 3 /tmp/sensor.backlog | head -2 | jq -r '"\(.ts) \(.values.flow)"' | awk '{print $1, $2+0}')"
  [[ "$(grep -cxF -f <(echo "$want") <<<"$($Q points $d flow $((e - 60000)) "$(ms)" | awk '{print $1, $2+0}')")" == 2 ]] \
    && pass "$d: readings in the sensor's backlog are stored with the same timestamp and value" \
    || fail "$d: backlog readings not found in ThingsBoard"
}

# ---------------------------------------------------------------------------
# One link outage with live data. Window for gaps: 10 s before the cut .. 30 s after restore.
outage() {  # NAME NODE IF SECONDS
  local name=$1 node=$2 ifc=$3 secs=$4 s r e
  s="$(ms)"; link "$node" "$ifc" down; sleep "$secs"; link "$node" "$ifc" up; r="$(ms)"
  O_LANDED="$($Q landed "$r" 60 "${HOME_DEVS[@]}")"
  while (( $(ms) < r + 30000 )); do sleep 1; done
  e="$(ms)"; O_S=$s; O_R=$r; O_E=$e
  O_HOME="$(site_stats $((s-10000)) "$e" "${HOME_DEVS[@]}")"
  O_FACTORY="$(site_stats $((s-10000)) "$e" "${FACTORY_DEVS[@]}")"
  O_FARM="$(site_stats $((s-10000)) "$e" "${FARM_DEVS[@]}")"
  O_RC_HOME="$(sum_reconnects "$s" "${HOME_DEVS[@]}")"
  O_RC_FACTORY="$(sum_reconnects "$s" "${FACTORY_DEVS[@]}")"
  O_RC_FARM="$(sum_reconnects "$s" "${FARM_DEVS[@]}")"
  printf '    %-26s  largest gap  readings(min)   new pub / new TCP conn\n' "$name"
  printf '    Home    (6 sensors)          %5s s     %5s         %s\n' $O_HOME "$O_RC_HOME"
  printf '    Factory (6 sensors)          %5s s     %5s         %s\n' $O_FACTORY "$O_RC_FACTORY"
  printf '    Farm    (6 sensors)          %5s s     %5s         %s\n' $O_FARM "$O_RC_FARM"
}
# missing START END DEV... -> missing readings in total: the schedule is one reading per 5 s
# without drift, so a window of N s must hold N/5 readings (minus 1 for the window edges)
missing() {
  local s=$1 e=$2; shift 2
  $Q gaps "$s" "$e" "$@" | awk -v n=$(( (e - s) / 5000 - 1 )) '{split($3,x,"="); if (x[2] < n) m += n - x[2]} END {print m+0}'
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
      tcpdump -i eth3 -nn -tt -l "host 10.1.10.11 and tcp port $MP" >/dev/null 2>&1
    sleep 2
    local log_s; log_s="$(ms)"
    outage "$name" r-home eth1 "$secs"
    local cap; cap="$(docker logs p4-cap 2>&1)"; docker stop p4-cap >/dev/null 2>&1
    # window: 1 s from ThingsBoard's first reply carrying data (PUBACK or CONNACK) after the restore
    local m; m="$(awk -v r=$O_R -v mp="10.100.0.10.$MP >" '
        $1*1000 <= r {next}
        / 10\.1\.10\.11\.[0-9]+ > .* \[S\]/ {syn++}
        index($0, mp) && / length [1-9]/ { match($0, /length [0-9]+/); n = substr($0, RSTART+7, RLENGTH-7) + 0
                         if (!t0) t0 = $1
                         if ($1 - t0 <= 1.0) ack += n }
        END { printf "%.1f %d %d", t0 - r/1000, syn+0, ack/4 - (syn ? 1 : 0) }' <<<"$cap")"
    local resume syn acked; read -r resume syn acked <<<"$m"
    local hg hr; read -r hg hr <<<"$O_HOME"
    local first; first="$(awk '$2 == "none" {print 999; x=1; exit} $2+0 > m {m = $2+0} END {if (!x) printf "%.1f", m}' <<<"$O_LANDED")"
    # readings measured while the link was down, per Home sensor (all of them should be stored)
    local d n kept=""; for d in "${HOME_DEVS[@]}"; do
      n="$($Q gaps "$O_S" "$O_R" "$d" | grep -o 'readings=[0-9]*' | cut -d= -f2)"; kept+="$n "; done
    local ho hi; read -r ho hi <<<"$O_RC_HOME"
    local lines; lines="$(docker logs --since "$(iso "$log_s")" "$(c home-temperature)" 2>&1 | sed 's/^/      /')"
    [[ $MP == 8883 ]] && acked="(not countable: TLS)"   # PUBACK = 4 bytes only in plain MQTT
    echo "    home-temperature: ThingsBoard answered again ${resume} s after the restore; new TCP connection: $([[ $syn -gt 0 ]] && echo yes || echo no); $acked PUBLISH acknowledged in that second"
    echo "    readings measured during the outage and stored, per Home sensor: $kept(one per 5 s -> about $((secs / 5)))"
    echo "    home-temperature log during the test:"; echo "${lines:-      (no lines)}"
    echo "    Home reconnects (6 sensors): $ho new mosquitto_pub processes, $hi new TCP connections"
    le "$(gap_of "$O_FACTORY")" 7 && le "$(gap_of "$O_FARM")" 7 && [[ "$O_RC_FACTORY $O_RC_FARM" == "0 0 0 0" ]] \
      && pass "$name: Factory and Farm unaffected (largest gap $(gap_of "$O_FACTORY") / $(gap_of "$O_FARM") s, 0 reconnects)" \
      || fail "$name: Factory/Farm gaps $(gap_of "$O_FACTORY") / $(gap_of "$O_FARM") s, reconnects $O_RC_FACTORY / $O_RC_FARM"
    local miss; miss="$(missing "$O_S" "$((O_R + 5000))" "${HOME_DEVS[@]}")"
    [[ "$miss" == 0 ]] && le "$hg" 8 && pass "$name: no Home reading lost: 0 missing, largest gap ${hg} s in the stored data; the outage was filled in afterwards" \
               || fail "$name: $miss Home readings missing, largest gap ${hg} s"
    le "$first" "$F3_LIMIT" && pass "$name: live data of all 6 Home sensors back within ${first} s of the restore (limit $F3_LIMIT s)" \
                   || fail "$name: live Home data back only after ${first} s: $(xargs <<<"$O_LANDED")"
    if [[ $secs == 15 ]]; then
      [[ "$O_RC_HOME" == "0 0" ]] && pass "$name: connections survived (0 reconnects)" || fail "$name: Home reconnects $O_RC_HOME"
    else
      # One new connection per sensor is normal. Right when L1 returns, the first TCP connection
      # of a connect attempt can fail before MQTT is up; libmosquitto then opens a second one
      # inside the same mosquitto_pub (seen once in 4 runs with TLS + WireGuard, Phase 6).
      # More than 2 per sensor would mean a reconnect storm.
      if [[ "$hi" == 6 ]]; then pass "$name: each Home sensor opened exactly 1 new connection (after $ho attempts in total)"
      elif (( hi > 6 && hi <= 12 )); then pass "$name: $hi new Home connections for 6 sensors ($((hi - 6)) extra TCP connection(s) inside a connect attempt, at most 2 per sensor; no reconnect storm)"
      else fail "$name: $hi new Home connections, expected 6 to 12"; fi
    fi
    F_TABLE+=("$name|$hg / $(gap_of "$O_FACTORY") / $(gap_of "$O_FARM") s|${O_RC_HOME// //} ${O_RC_FACTORY// //} ${O_RC_FARM// //}|live Home data interrupted ${secs} s + ${first} s, nothing lost")
  done
}

# ThingsBoard CPU from its cgroup (cpu.stat usage_usec), one sample per second, in % of one core
tb_cpu_sampler() {  # SECONDS OUTFILE (runs in the background)
  local f="/sys/fs/cgroup/system.slice/docker-$(docker inspect -f '{{.Id}}' "$TB").scope/cpu.stat" i u0 u1 t0 t1
  read -r _ u0 < "$f"; t0="$(ms)"
  for ((i=1; i<=$1; i++)); do sleep 1; read -r _ u1 < "$f" 2>/dev/null || continue; t1="$(ms)"
    (( u1 >= u0 && t1 > t0 )) && echo "$i $(( (u1 - u0) / (t1 - t0) / 10 ))"; u0=$u1; t0=$t1; done > "$2"
}
cpu_stats() { awk '{s += $2; if ($2 > m) m = $2; n++} END {if (n) printf "mean %.0f %%, peak %d %% (%d samples, 100 %% = one core)", s/n, m, n}' "$1"; }

test_f4() {
  section "7. F4 ThingsBoard restart + lab/attach-thingsboard.sh"
  local s a e i
  tb_cpu_sampler 10 /tmp/p4-cpu-idle
  s="$(ms)"
  docker restart "$TB" >/dev/null
  for ((i=0; i<90; i++)); do  # HTTP up
    [[ "$(curl -s -o /dev/null -w '%{http_code}' "$TB_URL/login")" == 200 ]] && break; sleep 2
  done
  lab/attach-thingsboard.sh >/dev/null 2>&1 && pass "F4: ThingsBoard up after $(( ($(ms) - s) / 1000 )) s, attach script OK" \
                                            || fail "F4: attach script failed"
  a="$(ms)"
  tb_cpu_sampler 40 /tmp/p4-cpu-burst & local cpu_pid=$!
  local back last n   # when is a reading measured after the attach visible, per device?
  back="$($Q landed "$a" 180 2>/tmp/p4-poll)"; echo "    $(cat /tmp/p4-poll)"; rm -f /tmp/p4-poll; n="$(grep -vc none <<<"$back")"
  last="$(awk '$2+0 > m {m = $2+0} END {printf "%.1f", m}' <<<"$back")"
  [[ "$n" == 18 ]] && pass "F4: live data of 18 of 18 back ${last} s after the attach ($(awk -v l="$last" -v d=$((a - s)) 'BEGIN{printf "%.0f", l + d/1000}') s after the restart command)" \
                   || fail "F4: only $n of 18 sending again"
  echo "    first new reading visible (s after attach): $(sort -k2 -n <<<"$back" | awk '{printf "%s %s  ", $1, $2}')"
  # spread of the reconnects: mosquitto_pub retry delays and connection times from the logs
  local delays; delays="$(for d in "${DEVS[@]}"; do docker logs --since "$(iso "$s")" "$(c "$d")" 2>&1 | grep -o 'retry in [0-9.]*s' | grep -o '[0-9.]*'; done)"
  local nd; nd="$(grep -c . <<<"$delays")"
  local outer inner; read -r outer inner <<<"$(sum_reconnects "$s" "${DEVS[@]}")"
  echo "    during the restart: $outer new mosquitto_pub processes, $inner new TCP connections;"
  echo "    retry delays logged: $nd, min $(sort -n <<<"$delays" | head -1) s, max $(sort -n <<<"$delays" | tail -1) s, mean $(awk '{s+=$1} END {if (NR) printf "%.1f", s/NR}' <<<"$delays") s"
  local ups; ups="$(for d in "${DEVS[@]}"; do docker logs --since "$(iso "$s")" "$(c "$d")" 2>&1 | grep 'MQTT connection up' | head -1 | cut -c12-19; done | sort)"
  echo "    'MQTT connection up' after the restart (UTC, per sensor; only possible once attached): $(uniq -c <<<"$ups" | awk '{printf "%s x%s  ", $2, $1}')"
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
  wait "$cpu_pid" 2>/dev/null
  echo "    ThingsBoard CPU before the restart (10 s, normal load): $(cpu_stats /tmp/p4-cpu-idle)"
  echo "    ThingsBoard CPU in the 40 s after the attach (reconnect burst): $(cpu_stats /tmp/p4-cpu-burst)"
  echo "      per second: $(awk '{printf "%ss:%s%% ", $1, $2}' /tmp/p4-cpu-burst)"
  sleep 10; e="$(ms)"
  local g; g="$(gap_of "$(site_stats $((s-10000)) "$e" "${DEVS[@]}")")"
  local miss; miss="$(missing "$s" "$((e - 5000))" "${DEVS[@]}")"
  [[ "$miss" == 0 ]] && le "$g" 8 && pass "F4: no reading lost during the restart: 0 missing, largest gap of all 18 in the stored data ${g} s" \
            || fail "F4: $miss readings missing, largest gap ${g} s"
  F_TABLE+=("F4 ThingsBoard restart|$g s (all 18)|$outer/$inner (18 sensors)|up after $(( (a - s) / 1000 )) s, live data back ${last} s after attach, nothing lost")
}

test_keepalive() {
  # 130 s: longer than the 60 s asked for, because ThingsBoard checks for inactive devices only
  # every 60 s; this covers two checks with the last reading more than 30 s old.
  section "7. K: /tmp/pause for 130 s on home-humidity (inactivityTimeout 30 s, keepalive 30 s)"
  local d=home-humidity s states="" la1 age
  s="$(ms)"
  docker exec "$(c $d)" touch /tmp/pause
  while (( $(ms) < s + 130000 )); do
    states+="$(( ($(ms) - s) / 1000 ))s:$($Q active $d) "; sleep 5
  done
  la1="$($Q attr lastActivityTime $d | awk '{print $2}')"; age=$(( ($(ms) - la1) / 1000 ))
  docker exec "$(c $d)" rm -f /tmp/pause
  sleep 12
  local after; after="$($Q active $d)"
  local conns; conns="$(docker exec "$(c $d)" netstat -tn | awk -v p=":$MP$" '$6 == "ESTABLISHED" && $5 ~ p' | wc -l)"
  local gap; gap="$($Q gaps $((s - 10000)) "$(ms)" $d | grep -o 'maxgap=[0-9.]*' | cut -d= -f2)"
  echo "    active over time: $states"
  echo "    end of the pause: lastActivityTime ${age} s ago although no reading was sent; data gap ${gap} s"
  if grep -q ':false' <<<"$states"; then
    KEEPALIVE_ANSWER="$d was marked INACTIVE during the pause"
  else
    KEEPALIVE_ANSWER="$d stayed ACTIVE: keepalive pings count as activity"
  fi
  pass "K recorded: $KEEPALIVE_ANSWER"
  le 120 "$gap" && pass "K: really no readings during the pause (gap ${gap} s)" || fail "K: data gap only ${gap} s"
  [[ "$after" == true && "$conns" == 1 && "$(reconnects $d "$s")" == "0 0" ]] \
    && pass "K: after the pause: active, sending, still the same connection" \
    || fail "K: after the pause: active=$after connections=$conns reconnects=$(reconnects $d "$s")"
  F_TABLE+=("K pause 130 s|$gap s (home-humidity)|0/0|$KEEPALIVE_ANSWER")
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

if [[ -n "${ONLY:-}" ]]; then
  for t in $ONLY; do "test_$t"; done
  summary "Phase 4 (only: $ONLY)"; exit
fi

test_provisioning
test_fresh
test_ranges
test_connections
test_inject
test_client_ts
if [[ "${FAILOVER:-1}" == 1 ]]; then test_failover; else section "7. Failover skipped (FAILOVER=0)"; fi
test_tokens
test_resources

summary "Phase 4"
