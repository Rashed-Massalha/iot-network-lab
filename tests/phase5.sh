#!/usr/bin/env bash
# Phase 5 tests: network-layer security measures (security/*.sh) and demos (demos/*.sh).
#   1. earlier phases pass with security OFF: run by tests/run_all.sh before this file
#   2. toggles: idempotent (on/on and off/off change nothing), status is right
#   3. all ON: 18 sensors active, every key fresh, no gaps
#   4. all ON: failover F1-F4 of Phase 4 (same gap and reconnect limits)
#   5. demos 01-10 (before and after)
#   6. MTU: large MQTT message with everything on; MSS on r-cloud eth3; clamping works
#   7. ospf-auth off and on while the sensors run: no reconnects
#   8. isolation matrix: every sensor -> other VLANs, other sites (blocked), MQTT (allowed)
#   9. redeploy + attach + apply-state: state matches security/state.conf
#  10. resources with everything on
# Phase 6: these tests cover the 9 network measures (security/all.sh ... network). The Phase 6
# encryption measures stay as they are (tests/run_all.sh switches them off before this file);
# test 9's apply-state.sh switches them on, so they are switched off again afterwards if they
# were off at the start.
# Usage: tests/phase5.sh                    (~25 min; restarts ThingsBoard and redeploys the lab)
#        ONLY="toggles matrix" tests/phase5.sh     tests: toggles all_on matrix mtu ospf_auth
#                                                  demos failover redeploy resources
set -uo pipefail
. "$(dirname "$0")/../security/lib.sh"
. "$PROJECT_DIR/tests/lib.sh"
load_env

Q="python3 tests/tb_query.py"
TB_IP=10.100.0.10
ms() { date +%s%3N; }
iso() { date -u -d "@$(( $1 / 1000 ))" +%Y-%m-%dT%H:%M:%SZ; }
mapfile -t DEVS < <(awk '!/^[[:space:]]*#/ && NF {print $1}' sensors/devices.conf)
max_gap() { $Q gaps "$@" | awk '{split($2,a,"="); if (a[2]+0 > m) m = a[2]+0} END {printf "%.1f", m}'; }
le() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a<=b)}'; }
reconnects_since() { local d n=0; for d in "${DEVS[@]}"; do n=$((n + $(docker logs --since "$(iso "$1")" "$(c "$d")" 2>&1 | grep -c 'connect attempt'))); done; echo $n; }
wait_fresh() { local i; for ((i=0; i<$1; i+=3)); do $Q fresh 12 >/dev/null 2>&1 && return 0; sleep 3; done; return 1; }
all_on() { security/all.sh on network >/dev/null && [[ "$(security/all.sh status network | grep -vc ': on')" == 0 ]]; }
ENC_AT_START="$(security/all.sh status encryption | grep -c ': on')"
# The demos and test 9 restore the wanted state with apply-state.sh. While this file runs, the
# wanted state of the Phase 6 measures is what it was at the start (off under tests/run_all.sh).
if [[ $ENC_AT_START == 0 ]]; then
  P5_STATE="$(mktemp /tmp/phase5-state.XXXXXX)"
  awk -v enc="$ENC_MEASURES" 'BEGIN {n = split(enc, e, " "); for (i = 1; i <= n; i++) off[e[i]] = 1}
       ($1 in off) {print $1, "off"; next} {print}' security/state.conf > "$P5_STATE"
  export IOT_STATE_CONF="$P5_STATE"; trap 'rm -f "$P5_STATE"' EXIT
fi

# fingerprint of everything the toggles can change (no counters, no key)
fp_node() {
  case $1 in
    sw-*) sh_node "$1" "nft -s -t list ruleset; bridge vlan show";;
    *)    sh_node "$1" "nft -s -t list ruleset 2>/dev/null; pidof ulogd; vtysh -c 'show running-config' | grep -E 'ip ospf (passive|authentication)'";;
  esac; }
fingerprint() { parallel fp_node $ALL_ROUTERS $SWITCHES | sha256sum | cut -c1-12; }

test_toggles() {
  section "2. Toggles: idempotent, status correct"
  local want m o s a b bad
  for want in off on; do
    bad=""; security/all.sh $want network >/dev/null
    for m in $NET_MEASURES; do
      s="$("security/$m.sh" status)"; [[ "$s" == "$m: $want"* ]] || bad+="[status after $want: $s] "
    done
    a="$(fingerprint)"
    for m in $NET_MEASURES; do
      o="$("security/$m.sh" $want)"; [[ "$o" == *"(no change)"* ]] || bad+="[second $want: $o] "
    done
    b="$(fingerprint)"
    [[ -z "$bad" && "$a" == "$b" ]] && pass "9 measures, $want twice: status '$want', second run reports 'no change', rules identical ($a)" \
                                    || fail "$want twice: $bad fingerprint $a -> $b"
  done
  on_node r-farm nft delete table inet iot_vlan_acl       # break one router by hand
  s="$(security/vlan-acl.sh status)"; [[ "$s" == *partial* ]] && pass "a measure missing on one router is reported: $s" || fail "status: $s"
  o="$(security/vlan-acl.sh on)"; [[ "$o" == *"changed: r-farm)"* ]] && pass "'on' repairs only that router: $o" || fail "repair: $o"
  local n; n="$(for r in $FW_ROUTERS; do on_node "$r" nft list table inet iot_baseline 2>/dev/null | grep -c maxseg; done | paste -sd+ | bc)"
  security/all.sh off network >/dev/null
  local n2; n2="$(for r in $FW_ROUTERS; do on_node "$r" nft list table inet iot_baseline 2>/dev/null | grep -c maxseg; done | paste -sd+ | bc)"
  [[ "$n $n2" == "4 4" ]] && pass "MSS clamping present on r-home, r-factory, r-farm, r-cloud with everything on and off" || fail "baseline: on $n, off $n2 of 4"
  local isp; isp="$(for r in r-isp1 r-isp2; do on_node "$r" nft list ruleset; done)"
  [[ -z "$isp" ]] && pass "r-isp1 and r-isp2 have no firewall rules at all" || fail "rules on an ISP router"
  all_on && pass "all measures on" || fail "all on: $(security/all.sh status network | grep -v ': on' | xargs)"
}

test_all_on() {
  section "3. All ON: sensors unaffected"
  all_on || fail "not all measures are on"
  wait_fresh 60; local s; s="$(ms)"; sleep 45
  local o; o="$($Q fresh 15 2>&1)" && pass "18 of 18 devices active, every key newer than 15 s" || fail "$(grep BAD <<<"$o" | xargs)"
  local g; g="$(max_gap "$((s - 5000))" "$(ms)" "${DEVS[@]}")"
  le "$g" 7 && [[ "$g" != 0.0 ]] && pass "no gaps: largest gap ${g} s in 50 s" || fail "largest gap ${g} s"
  local n; n="$(reconnects_since "$s")"; [[ $n == 0 ]] && pass "0 reconnects" || fail "$n reconnects"
}

# one line per sensor: "<sensor> <target> <kind> yes|no" for 2 other VLANs, 2 other sites, MQTT
probe_sensor() {
  local d=$1 site vlan ip s v t; read -r site vlan ip <<<"$(awk -v d="$d" '$1 == d {split($4,a,"."); print a[2], $3, $4}' sensors/devices.conf)"
  local tg=""
  for v in 10 20 30; do [[ $v != "$vlan" ]] && tg+="vlan:10.$site.$v.11 "; done
  for s in 1 2 3; do [[ $s != "$site" ]] && tg+="site:10.$s.$vlan.11 "; done
  docker exec "$(c "$d")" sh -c "for t in $tg; do ( if ping -c 2 -W 1 \${t#*:} >/dev/null 2>&1; then r=yes; else r=no; fi; echo $d \${t#*:} \${t%%:*} \$r ) & done
    if nc -z -w 3 $TB_IP 1883; then r=yes; else r=no; fi; echo $d $TB_IP:1883 mqtt \$r; wait"
}
test_matrix() {
  section "8. Isolation matrix: every sensor, every other VLAN and site"
  local st want o
  for st in off on; do
    security/vlan-acl.sh $st >/dev/null; security/site-isolation.sh $st >/dev/null
    # Without isolation, Home <-> Farm traffic would cross r-cloud: open that too for the control run.
    [[ $st == off ]] && security/cloud-firewall.sh off >/dev/null || security/cloud-firewall.sh on >/dev/null
    o="$(parallel probe_sensor "${DEVS[@]}")"
    [[ $st == off ]] && want=yes || want=no
    local v s m; v="$(grep -c " vlan $want" <<<"$o")"; s="$(grep -c " site $want" <<<"$o")"; m="$(grep -c " mqtt yes" <<<"$o")"
    [[ "$v $s $m" == "36 36 18" ]] \
      && pass "measures $st: $([[ $st == off ]] && echo reachable || echo blocked) 36 of 36 other-VLAN and 36 of 36 other-site pairs; ThingsBoard:1883 reachable from 18 of 18" \
      || fail "measures $st: vlan $v/36, site $s/36 as expected, mqtt $m/18: $(grep -vE " (vlan|site) $want| mqtt yes" <<<"$o" | head -5 | xargs)"
  done
}

# big_publish SENSOR BYTES: one MQTT message of that size as test-sensor-01 from a sensor's
# network; reads the length back through REST. The token goes through stdin into an options file.
big_publish() {
  local d=$1 n=$2 mark; mark="m$(ms)"
  printf -- '-u %s\n' "$TEST_DEVICE_TOKEN" | docker exec -i "$(c "$d")" sh -c "umask 077; mkdir -p /tmp/big && cat > /tmp/big/mosquitto_pub
    P=\$(head -c $n /dev/zero | tr '\0' x); echo '{\"blob\":\"'$mark\$P'\"}' | XDG_CONFIG_HOME=/tmp/big timeout 15 mosquitto_pub -h $TB_IP -p 1883 -i big-test -q 1 -t v1/devices/me/telemetry -s; rm -rf /tmp/big" || return 1
  sleep 2
  local jwt id; jwt="$(tb_login)"; id="$(tb_get "$jwt" "/api/tenant/devices?deviceName=$TEST_DEVICE_NAME" | jq -r .id.id)"
  tb_get "$jwt" "/api/plugins/telemetry/DEVICE/$id/values/timeseries?keys=blob" | jq -r '.blob[0].value' | awk -v m="$mark" -v n="$n" 'index($0, m) == 1 {print length($0) - length(m)}'
}
syn_mss() {  # prints the MSS values of handshakes seen on r-cloud eth3 while COMMAND runs
  docker rm -f p5-cap >/dev/null 2>&1
  docker run -d --name p5-cap --network "container:$(c r-cloud)" iot-lab/attacker:1.1 tcpdump -i eth3 -nn -l 'tcp port 1883 and tcp[tcpflags] & tcp-syn != 0' >/dev/null; sleep 2
  "$@" > /tmp/p5-big 2>&1; sleep 1; docker stop -t 1 p5-cap >/dev/null
  docker logs p5-cap 2>/dev/null | grep -F '10.1.10.11' | sed -nE 's/.*Flags \[(S\.?)\].*mss ([0-9]+).*/\1=\2/p' | xargs; docker rm -f p5-cap >/dev/null
}
ospf_full() { local r; for r in $ALL_ROUTERS; do on_node "$r" vtysh -c 'show ip ospf neighbor' | grep -c Full; done | paste -sd+ | bc; }
# probe: 100 pings r-home loopback -> r-cloud loopback, one every 0.1 s; prints . (answer) or X
probe() { docker exec "$(c r-home)" sh -c 'i=0; while [ $i -lt 100 ]; do if ping -c 1 -W 1 -I 10.255.0.1 10.255.0.21 >/dev/null 2>&1; then printf .; else printf X; fi; i=$((i+1)); sleep 0.1; done'; }
route_ok() { docker exec "$(c r-home)" ping -c 3 -i 0.2 -W 1 -I 10.255.0.1 10.255.0.21 >/dev/null 2>&1; }
test_mtu() {
  section "6. MTU and MSS with everything on"
  all_on || fail "not all measures are on"
  local m; m="$(syn_mss big_publish home-temperature 6000)"
  [[ "$(cat /tmp/p5-big)" == 6000 ]] && pass "6000-byte MQTT message home-temperature -> ThingsBoard stored completely" || fail "large message: '$(head -c 200 /tmp/p5-big)'"
  echo "    MSS on r-cloud eth3 (S = from the sensor, S. = from ThingsBoard): $m   (lab links have MTU $(sh_node r-home 'cat /sys/class/net/eth1/mtu'))"
  local old; old="$(sh_node r-home 'cat /sys/class/net/eth1/mtu')"
  # A smaller link in the middle (as a WireGuard tunnel will be in Phase 6): L1 at 1400.
  on_node r-home ip link set eth1 mtu 1400; on_node r-isp1 ip link set eth1 mtu 1400
  local t1; t1="$(ms)"; sleep 1; until [[ "$(ospf_full)" == 14 ]] && route_ok || (( $(ms) - t1 > 30000 )); do sleep 0.5; done
  wait_fresh 30
  m="$(syn_mss big_publish home-temperature 6000)"; local got; got="$(cat /tmp/p5-big)"
  on_node r-home ip link set eth1 mtu "$old"; on_node r-isp1 ip link set eth1 mtu "$old"
  local t0; t0="$(ms)"; until [[ "$(ospf_full)" == 14 ]] && route_ok || (( $(ms) - t0 > 30000 )); do sleep 0.5; done
  echo "    (OSPF resets an adjacency when the MTU changes: L1 Full and routing again $(( ($(ms) - t0) / 1000 )) s after the MTU was restored)"
  echo "    L1 at MTU 1400: MSS on r-cloud eth3: $m"
  [[ "$m" == *"S=1360"* ]] && pass "MSS clamping: r-home lowers the sensor's MSS to 1360 (1400 - 40)" || fail "MSS not clamped: $m"
  [[ "$got" == 6000 ]] && pass "6000-byte message also crosses the 1400-byte link completely" || fail "large message over the small link: '$got'"
}

test_ospf_auth() {
  section "7. ospf-auth off and on while the sensors run"
  wait_fresh 60; route_ok || fail "routing r-home -> r-cloud not working before the test"
  local s st t n lost a; s="$(ms)"
  for st in off on; do
    probe > /tmp/p5-ping &
    sleep 2; a="$(ms)"; security/ospf-auth.sh $st | sed 's/^/    /'; t=$(( $(ms) - a )); wait $!
    n="$(for r in $ALL_ROUTERS; do docker logs --since "$(iso "$a")" "$(c "$r")" 2>&1; done | grep -c 'Full -> \|from Full\|Full to')"
    lost="$(tr -cd X < /tmp/p5-ping | wc -c)"
    echo "    switching $st took ${t} ms; neighbours that left Full: $n; r-home -> r-cloud: $lost of $(wc -c < /tmp/p5-ping) pings lost: $(cat /tmp/p5-ping)"
    local full; full="$(ospf_full)"
    [[ $full == 14 ]] && pass "auth $st: all 7 links Full on both sides" || fail "auth $st: $full of 14 Full"
    [[ "$(wc -c < /tmp/p5-ping)" == 100 ]] && le "$lost" 50 && pass "auth $st: routing interrupted for about $(awk -v l="$lost" 'BEGIN{printf "%.1f", l/10}') s" || fail "auth $st: $lost pings lost"
  done
  sleep 12
  n="$(reconnects_since "$s")"; [[ $n == 0 ]] && pass "0 sensor reconnects" || fail "$n sensor reconnects"
  local g; g="$(max_gap "$((s - 5000))" "$(ms)" "${DEVS[@]}")"; le "$g" 7 && pass "no data gaps (largest ${g} s)" || fail "largest gap ${g} s"
}

test_demos() {
  section "5. Demos 01-10 (--quiet)"
  local o; o="$(demos/run_all.sh --quiet 01 02 03 04 05 06 07 08 09 10 2>&1)"; sed 's/^/  /' <<<"$o" | grep -vE '^ *$'
  local l; while read -r name res rest; do
    [[ $res == PASS ]] && pass "demo $name $rest" || fail "demo $name $rest"
  done < <(sed -n '/^=== Demos ===/,$p' <<<"$o" | tail -n +2 | grep .)
  [[ "$(sed -n '/^=== Demos ===/,$p' <<<"$o" | grep -c PASS)" == 10 ]] || fail "not all 10 demos passed"
}

test_failover() {
  section "4. All ON: failover F1-F4 (tests/phase4.sh)"
  all_on || fail "not all measures are on"; wait_fresh 60
  local o; o="$(ONLY="f1_f2 f3 f4" tests/phase4.sh 2>&1)"; local rc=$?; sed 's/^/  /' <<<"$o"
  [[ $rc == 0 ]] && pass "F1-F4 with every measure on: $(tail -1 <<<"$o")" || fail "F1-F4: $(tail -1 <<<"$o")"
  T_PASS=$((T_PASS + $(grep -c '^  PASS' <<<"$o"))); T_FAIL=$((T_FAIL + $(grep -c '^  FAIL' <<<"$o")))
  [[ "$(security/all.sh status network | grep -vc ': on')" == 0 ]] && pass "all measures still on afterwards (also after the ThingsBoard restart)" || fail "state changed: $(security/all.sh status network | grep -v ': on' | xargs)"
}

test_redeploy() {
  section "9. Redeploy + attach + apply-state"
  containerlab deploy -t lab/iot.clab.yml --reconfigure >/tmp/p5-deploy.log 2>&1 && pass "lab redeployed" || fail "deploy failed: $(tail -3 /tmp/p5-deploy.log | xargs)"
  lab/attach-thingsboard.sh >/dev/null 2>&1 && pass "ThingsBoard attached" || fail "attach failed"
  local o; o="$(security/apply-state.sh)" && pass "security/apply-state.sh: $(grep -c changed <<<"$o") measures applied" || fail "apply-state: $o"
  o="$(security/apply-state.sh --check)" && pass "state matches security/state.conf ($(grep -c '^ok' <<<"$o") of $(wc -w <<<"$MEASURES"))" || fail "$(grep DIFF <<<"$o")"
  wait_fresh 90 && pass "all 18 sensors deliver again" || fail "sensors not fresh after the redeploy"
  if [[ $ENC_AT_START == 0 ]]; then
    security/all.sh off encryption >/dev/null && wait_fresh 60 && pass "Phase 6 measures off again (as at the start of this file)" || fail "could not switch the Phase 6 measures off"
  fi
}

test_resources() {
  section "10. Resources with everything on (Phase 4: used 1.8 GiB, available 2.0 GiB; ThingsBoard 951 MiB)"
  free -h | sed 's/^/    /'
  docker stats --no-stream --format '{{.Name}} {{.CPUPerc}} {{.MemUsage}}' | awk '
    /clab-iot-(home|factory|farm)-/ {n++; split($3,m,"MiB"); s += m[1]; next} {print "    " $0}
    END {printf "    18 sensors: total %.1f MiB\n", s}'
  echo "    drop logs: $(for r in $FW_ROUTERS; do echo "$r $(sh_node "$r" 'cat /var/log/iot-drops.log* 2>/dev/null | wc -c') bytes;"; done | xargs)"
  pass "resources recorded"
}

for t in ${ONLY:-toggles all_on matrix mtu ospf_auth demos failover redeploy resources}; do "test_$t"; done
summary "Phase 5${ONLY:+ (only: $ONLY)}"
