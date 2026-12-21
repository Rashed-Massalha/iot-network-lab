#!/usr/bin/env bash
# Phase 6 tests: encryption (security/mqtt-tls.sh, x509.sh, wireguard.sh) with everything on.
#   1. earlier phases: run by tests/run_all.sh before this file (0-4 open, 5 with these off)
#   2. PKI: certificates verify against the lab CA, server SAN IP 10.100.0.10, keys mode 600,
#      nothing secret tracked by git
#   3. TLS listener: openssl s_client from a sensor's network: chain to the lab CA; TLS versions
#   4. ALL ON: 18 sensors active, every key fresh, no gaps; one connection to 8883, none to 1883
#   5. downgrade blocked: plain MQTT (1883) from a sensor dropped at r-cloud and logged
#   6. x509: own certificate in; no certificate, foreign-CA certificate and old token refused
#   7. WireGuard: recent handshakes; ISP links carry only UDP between loopbacks; traceroute
#   8. failover F1-F4 with everything on (tests/phase4.sh), TLS reconnect times
#   9. MTU: L1 at 1400: TLS + X.509 handshake and a 6000-byte publish through the tunnel
#  10. Phase 5 demos 01-10 with everything on;  10b. Phase 6 demos 11, 12, 14
#  11. toggles idempotent; mqtt-tls / x509 switches: one reconnect per sensor, spread, no loss
#  12. redeploy + attach + apply-state: back in the security/state.conf state
#  13. resources (and ThingsBoard CPU during the F4 reconnect burst, from test 8)
# Usage: tests/phase6.sh                   (~45 min; restarts ThingsBoard, redeploys the lab)
#        ONLY="pki x509" tests/phase6.sh   tests: pki tls_listener all_on downgrade x509 wireguard
#                                          mtu toggles demos6 demos5 failover redeploy resources
set -uo pipefail
. "$(dirname "$0")/../security/lib.sh"
. "$PROJECT_DIR/tests/lib.sh"
load_env
# Phase 7: the application-layer measures stay off in this file (tests/run_all.sh switches them
# off first); the demos' restore uses this copy of the wanted state with them off.
P6_STATE="$(state_with_off $APP_MEASURES)"; export IOT_STATE_CONF="$P6_STATE"; trap 'rm -f "$P6_STATE"' EXIT

Q="python3 tests/tb_query.py"
TB_IP=10.100.0.10
ms() { date +%s%3N; }
iso() { date -u -d "@$(( $1 / 1000 ))" +%Y-%m-%dT%H:%M:%SZ; }
le() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a<=b)}'; }
max_gap() { $Q gaps "$@" | awk '{split($2,a,"="); if (a[2]+0 > m) m = a[2]+0} END {printf "%.1f", m}'; }
wait_fresh() { local i; for ((i=0; i<$1; i+=3)); do $Q fresh 12 >/dev/null 2>&1 && return 0; sleep 3; done; return 1; }
p56_status() { security/all.sh status network; security/all.sh status encryption; }   # the 12 measures of Phases 5-6
all_on() { security/all.sh on network >/dev/null 2>&1; security/all.sh on encryption >/dev/null 2>&1; [[ "$(p56_status | grep -vc ': on')" == 0 ]]; }
attempts_of() { docker logs --since "$(iso "$2")" "$(c "$1")" 2>&1 | grep -c 'connect attempt'; }
conns_on() {  # PORT -> "sensors with exactly one ESTABLISHED connection to TB:PORT" / "total connections"
  local d n one=0 tot=0; for d in "${SENSORS[@]}"; do
    n="$(docker exec "$(c "$d")" netstat -tn 2>/dev/null | awk -v p="$TB_IP:$1\$" '$6 == "ESTABLISHED" && $5 ~ p' | wc -l)"
    [[ $n == 1 ]] && one=$((one + 1)); tot=$((tot + n)); done; echo "$one $tot"; }
ospf_full() { local r; for r in $ALL_ROUTERS; do on_node "$r" vtysh -c 'show ip ospf neighbor' | grep -c Full; done | paste -sd+ | bc; }
route_ok() { docker exec "$(c r-home)" ping -c 3 -i 0.2 -W 1 -I 10.255.0.1 10.255.0.21 >/dev/null 2>&1; }
wait_routing() { local t0; t0="$(ms)"; sleep 1; until [[ "$(ospf_full)" == 14 ]] && route_ok || (( $(ms) - t0 > 40000 )); do sleep 0.5; done; echo $(( ($(ms) - t0) / 1000 )); }
handshakes() {  # "router age_s" per r-cloud peer
  on_node r-cloud wg show wg0 latest-handshakes | while read -r k t; do
    for r in $SITE_ROUTERS; do [[ "$(cat secrets/wireguard/$r.pub)" == "$k" ]] && echo "$r $(( $(date +%s) - t ))"; done; done; }
run_demos() {  # NN... : runs demos/run_all.sh --quiet NN..., one PASS/FAIL per demo
  local o; o="$(demos/run_all.sh --quiet "$@" 2>&1)"; sed 's/^/  /' <<<"$o" | grep -vE '^ *$'
  local name res rest; while read -r name res rest; do
    [[ $res == PASS ]] && pass "demo $name $rest" || fail "demo $name $rest"
  done < <(sed -n '/^=== Demos ===/,$p' <<<"$o" | tail -n +2 | grep .)
}

test_pki() {
  section "2. PKI: certificates, SAN, key modes, nothing secret in git"
  local bad=0 c n=0
  for c in pki/server/server.crt pki/sensors/*/client.crt; do
    n=$((n + 1)); openssl verify -CAfile pki/ca/ca.crt "$c" >/dev/null 2>&1 || { bad=$((bad + 1)); echo "    not OK: $c"; }
  done
  [[ $bad == 0 && $n == 19 ]] && pass "openssl verify: $n of $n certificates (server + 18 sensors) verify against the lab CA" || fail "$bad of $n certificates do not verify"
  local cns; cns="$(for d in "${SENSORS[@]}"; do openssl x509 -in "pki/sensors/$d/client.crt" -noout -subject -nameopt multiline | awk -F' = ' '/commonName/ {print $2}' | grep -qx "$d" || echo "$d"; done)"
  [[ -z "$cns" ]] && pass "every sensor certificate has CN = its device name" || fail "CN wrong for: $(xargs <<<"$cns")"
  local san; san="$(openssl x509 -in pki/server/server.crt -noout -ext subjectAltName | tail -1 | xargs)"
  [[ "$san" == "IP Address:10.100.0.10" ]] && pass "server certificate: SAN $san" || fail "server SAN: '$san'"
  echo "    $(openssl x509 -in pki/ca/ca.crt -noout -subject -enddate | xargs); key $(openssl pkey -in pki/ca/ca.key -noout -text 2>/dev/null | grep -m1 -oE 'NIST CURVE: P-256|ASN1 OID: prime256v1')"
  echo "    server: $(openssl x509 -in pki/server/server.crt -noout -enddate); certificate size $(wc -c < pki/sensors/home-lights/client.crt) bytes (EC P-256)"
  local modes; modes="$(find pki secrets -name '*.key' -printf '%m\n' | sort | uniq -c | xargs)"
  [[ "$modes" =~ ^[0-9]+\ 600$ ]] && pass "all private keys (CA, server, sensors, foreign, WireGuard) are mode 600: $modes" || fail "key modes: $modes"
  local tracked; tracked="$(git ls-files | grep -E '\.key$|\.token$|\.pcap|^pki/|^secrets/|^demos/captures/|^sensors/mode/transport' || true)"
  [[ -z "$tracked" ]] && pass "git ls-files: no key, token, WireGuard key, capture or certificate folder tracked" || fail "tracked: $(xargs <<<"$tracked")"
  local hist; hist="$(git log --all --name-only --format= | grep -E '\.key$|\.token$|\.pcap|^pki/|^secrets/' | sort -u || true)"
  [[ -z "$hist" ]] && pass "git history: none of these was ever committed" || fail "in the history: $(xargs <<<"$hist")"
  local ig; for ig in pki/ca/ca.key secrets/wireguard/r-home.key demos/captures/x.pcap sensors/tokens/x.token sensors/mode/transport; do
    git check-ignore -q "$ig" || break; ig=ok; done
  [[ $ig == ok ]] && pass "git check-ignore: pki/, secrets/, demos/captures/, sensors/tokens/, sensors/mode/transport are ignored" || fail "not git-ignored: $ig"
  local v; v="$(docker run --rm -v tb-mqtt-tls:/tls:ro alpine:3.22 stat -c '%n %u %a' /tls/server.key)"
  [[ "$v" == "/tls/server.key 799 600" ]] && pass "ThingsBoard's key in the Docker volume tb-mqtt-tls: owner uid 799, mode 600" || fail "volume key: $v"
  [[ "$(stat -c %a pki/server/server.key)" == 600 ]] && pass "pki/server/server.key in the repo folder stays mode 600 (owner $(stat -c %U pki/server/server.key))" || fail "server key mode in pki/"
}

test_tls_listener() {
  section "3. TLS listener 10.100.0.10:8883 seen from home-lights' network"
  local o; o="$(docker run --rm --network "container:$(c home-lights)" -v "$PROJECT_DIR/pki/public:/c:ro" "$ATTACKER_IMG" sh -c \
     "openssl s_client -connect $TB_IP:8883 -CAfile /c/ca.crt -verify_return_error -verify_ip $TB_IP -showcerts </dev/null 2>&1")"
  grep -E '^ *[0-9] s:|^ *i:|^depth|Verify return code|^New|^Server Temp Key|Peer signature type' <<<"$o" | head -10 | sed 's/^/    /'
  grep -q 'Verify return code: 0 (ok)' <<<"$o" && grep -q 'depth=1 O=IoT network lab, CN=IoT lab CA' <<<"$o" \
    && pass "valid chain: server certificate (SAN 10.100.0.10) -> IoT lab CA, verified with -verify_ip" || fail "chain not verified"
  local v acc="" rej=""
  for v in tls1 tls1_1 tls1_2 tls1_3; do
    o="$(docker run --rm --network "container:$(c home-lights)" -v "$PROJECT_DIR/pki/public:/c:ro" "$ATTACKER_IMG" sh -c \
         "openssl s_client -connect $TB_IP:8883 -$v -cipher 'DEFAULT:@SECLEVEL=0' -CAfile /c/ca.crt -brief </dev/null 2>&1")"
    if grep -q '^Protocol version:' <<<"$o"; then acc+="$(grep -m1 '^Protocol version:' <<<"$o" | awk '{print $3}')/$(grep -m1 '^Ciphersuite:' <<<"$o" | awk '{print $2}') "
    else rej+="$v "; fi
  done
  echo "    accepted: ${acc:-none}   refused: ${rej:-none}"
  TLS_VERSIONS="accepted: ${acc:-none}; refused: ${rej:-none}"
  [[ "$acc" == *TLSv1.2* && "$acc" == *TLSv1.3* && "$acc" != *"TLSv1/"* && "$acc" != *TLSv1.1* ]] \
    && pass "TLS versions: only 1.2 and 1.3 accepted (1.0 and 1.1 refused)" || fail "TLS versions: $TLS_VERSIONS"
}

test_all_on() {
  section "4. ALL ON (Phase 5 + Phase 6): sensors unaffected"
  all_on && pass "all 12 measures on" || fail "not all on: $(p56_status | grep -v ': on' | xargs)"
  wait_fresh 90; local s; s="$(ms)"; sleep 45
  local o; o="$($Q fresh 15 2>&1)" && pass "18 of 18 devices active, every key newer than 15 s" || fail "$(grep BAD <<<"$o" | xargs)"
  local g; g="$(max_gap "$((s - 5000))" "$(ms)" "${SENSORS[@]}")"
  le "$g" 7 && [[ "$g" != 0.0 ]] && pass "no gaps: largest gap ${g} s in 50 s" || fail "largest gap ${g} s"
  local a b; read -r a _ <<<"$(conns_on 8883)"; read -r _ b <<<"$(conns_on 1883)"
  [[ "$a $b" == "18 0" ]] && pass "every sensor: exactly one connection to $TB_IP:8883, none to 1883" || fail "8883: $a of 18 sensors with one connection; 1883 connections: $b"
  local m; m="$(for d in "${SENSORS[@]}"; do docker logs --tail 30 "$(c "$d")" 2>&1 | grep 'connect attempt' | tail -1 | grep -o 'mode [a-z0-9]*'; done | sort | uniq -c | xargs)"
  echo "    last connect per sensor: $m"
}

test_downgrade() {
  section "5. Downgrade blocked: plain MQTT (1883) from a sensor while mqtt-tls is on"
  all_on || fail "not all measures on"
  local b0 c0 b1 c1
  b0="$(sh_node r-cloud "grep -c 'mqtt-tls/plain' /var/log/iot-drops.log 2>/dev/null")"
  c0="$(on_node r-cloud nft list chain inet iot_mqtt_tls drop_plain | grep -oE 'packets [0-9]+' | cut -d' ' -f2)"
  if attack_nc="$(docker run --rm --network "container:$(c home-temperature)" "$ATTACKER_IMG" nc -z -w 3 $TB_IP 1883 2>&1)"; then
    fail "home-temperature reaches $TB_IP:1883"
  else
    pass "home-temperature -> $TB_IP:1883: no answer (dropped at r-cloud)"
  fi
  sleep 1
  b1="$(sh_node r-cloud "grep -c 'mqtt-tls/plain' /var/log/iot-drops.log 2>/dev/null")"
  c1="$(on_node r-cloud nft list chain inet iot_mqtt_tls drop_plain | grep -oE 'packets [0-9]+' | cut -d' ' -f2)"
  echo "    drop counter iot_mqtt_tls: $c0 -> $c1; log lines: $b0 -> $b1"
  security/drop-log.sh r-cloud 40 2>/dev/null | grep 'mqtt-tls/plain' | tail -1 | cut -c1-170 | sed 's/^/    /'
  (( c1 > c0 )) && (( b1 > b0 )) && pass "dropped by r-cloud's mqtt-tls rule and logged (security/drop-log.sh r-cloud)" || fail "counter $c0->$c1, log $b0->$b1"
  local o; o="$(mqtt_try home-temperature 1883 token:sensors/tokens/home-temperature.token)"; [[ $? != 0 ]] \
    && pass "a full MQTT login over plain 1883 fails too ($(head -c 60 <<<"$o"))" || fail "plain MQTT login worked"
}

test_x509() {
  section "6. X.509 client authentication (x509 on)"
  all_on || fail "not all measures on"
  [[ -s pki/foreign/client.crt ]] || scripts/pki/pki.sh foreign >/dev/null
  local o
  o="$(mqtt_try home-front-door 8883 cert:pki/sensors/home-front-door)" && pass "own certificate, no token: accepted" || fail "own certificate refused: $o"
  o="$(mqtt_try home-front-door 8883 none:pki/public)"; [[ $? != 0 ]] && pass "no certificate (TLS only): refused ($(head -c 70 <<<"$o"))" || fail "no certificate accepted"
  o="$(mqtt_try home-front-door 8883 cert:pki/foreign)"; [[ $? != 0 ]] && pass "certificate CN=home-front-door from a foreign CA: refused ($(head -c 70 <<<"$o"))" || fail "foreign certificate accepted"
  o="$(mqtt_try home-front-door 8883 token:sensors/tokens/home-front-door.token)"; [[ $? != 0 ]] && pass "old access token over TLS: refused ($(head -c 70 <<<"$o"))" || fail "old token accepted"
  local t; t="$(tb_api GET "/api/device/$(tb_device_id home-front-door)/credentials" | jq -r .credentialsType)"
  echo "    ThingsBoard credentials of home-front-door: $t"
}

test_wireguard() {
  section "7. WireGuard: handshakes, what the ISP links carry, traceroute"
  all_on || fail "not all measures on"
  local h; h="$(handshakes)"; echo "    r-cloud's peers, last handshake (s ago): $(xargs <<<"$h")"
  [[ "$(awk '$2 >= 0 && $2 < 180' <<<"$h" | wc -l)" == 3 ]] && pass "all 3 tunnels have a recent handshake (< 180 s)" || fail "handshakes: $(xargs <<<"$h")"
  local r f; for r in r-isp1 r-isp2; do
    f="/tmp/p6-$r.txt"; timeout 14 docker run --rm --network "container:$(c "$r")" "$ATTACKER_IMG" tcpdump -i any -nn -l 'not ip proto 89' > "$f" 2>/dev/null &
  done; wait
  for r in r-isp1 r-isp2; do
    f="/tmp/p6-$r.txt"
    local wg sensor other; wg="$(grep -cE ' 10\.255\.0\.[0-9]+\.51820 > 10\.255\.0\.[0-9]+\.51820: UDP' "$f")"
    sensor="$(grep -cE '10\.[123]\.(10|20|30)\.[0-9]+' "$f")"; other="$(grep -vE ' 10\.255\.0\.[0-9]+\.51820 > 10\.255\.0\.[0-9]+\.51820: UDP' "$f" | grep -c ' IP ')"
    echo "    $r, 12 s, all interfaces: $wg WireGuard packets (loopback <-> loopback), $sensor packets with a sensor address, $other other IPv4 packets"
    [[ $wg -gt 0 && $sensor == 0 ]] && pass "$r: sensor traffic only as UDP 51820 between router loopbacks; no sensor address visible" || fail "$r: wg $wg, sensor addresses $sensor"
  done
  rm -f /tmp/p6-r-isp*.txt
  local isp hops n=0 x; isp="$(for r in r-isp1 r-isp2; do on_node $r ip -4 -o addr show | awk '{split($4,a,"/"); print a[1]}'; done | grep -v '^127\.' | xargs)"
  hops="$(docker run --rm --network "container:$(c home-temperature)" "$ATTACKER_IMG" traceroute -I -n -q 1 -w 1 -m 8 $TB_IP 2>/dev/null | awk 'NR > 1 {print $2}' | xargs)"
  for x in $hops; do [[ " $isp " == *" $x "* ]] && n=$((n + 1)); done
  echo "    traceroute home-temperature -> $TB_IP: $hops"
  [[ $n == 0 && " $hops " == *" 10.254.0.1 "* && " $hops " == *" $TB_IP "* ]] && pass "traceroute: no ISP hop (gateway, r-cloud tunnel end 10.254.0.1, ThingsBoard)" || fail "traceroute shows $n ISP hops: $hops"
  echo "    tunnel MTU: $(for r in $FW_ROUTERS; do echo -n "$r $(sh_node $r 'cat /sys/class/net/wg0/mtu')  "; done)"
}

test_failover() {
  section "8. Failover F1-F4 with everything on (tests/phase4.sh)"
  all_on || fail "not all measures on"; wait_fresh 60
  local h0; h0="$(handshakes)"
  local o; o="$(ONLY="f1_f2 f3 f4" tests/phase4.sh 2>&1)"; local rc=$?; sed 's/^/  /' <<<"$o"
  T_PASS=$((T_PASS + $(grep -c '^  PASS' <<<"$o"))); T_FAIL=$((T_FAIL + $(grep -c '^  FAIL' <<<"$o")))
  [[ $rc == 0 ]] && pass "F1-F4 with all 12 measures on: $(tail -1 <<<"$o")" || fail "F1-F4: $(tail -1 <<<"$o")"
  F4_CPU="$(grep -E 'ThingsBoard CPU' <<<"$o" | sed 's/^ *//')"
  [[ "$(p56_status | grep -vc ': on')" == 0 ]] && pass "all measures still on afterwards (ThingsBoard restart included)" || fail "state changed: $(p56_status | grep -v ': on' | xargs)"
  local h; h="$(handshakes)"; echo "    handshakes before: $(xargs <<<"$h0"); after: $(xargs <<<"$h")"
  [[ "$(awk '$2 < 180' <<<"$h" | wc -l)" == 3 ]] && pass "the 3 tunnels are up after the failover tests (recent handshakes)" || fail "tunnels: $(xargs <<<"$h")"
}

big_attr() {  # NODE BYTES: one MQTT message with a BYTES-long client attribute, X.509 login, read back via REST
  local d=$1 n=$2 mark; mark="m$(ms)"
  local payload; payload="$(head -c "$n" /dev/zero | tr '\0' x)"
  mqtt_try "$d" 8883 "cert:pki/sensors/$d" "mtu-test-$$" v1/devices/me/attributes "{\"mtu_test\":\"$mark$payload\"}" >/tmp/p6-big.err 2>&1 || { cat /tmp/p6-big.err; return 1; }
  sleep 2
  tb_api GET "/api/plugins/telemetry/DEVICE/$(tb_device_id "$d")/values/attributes/CLIENT_SCOPE?keys=mtu_test" \
    | jq -r '.[0].value' | awk -v m="$mark" 'index($0, m) == 1 {print length($0) - length(m)}'
}
syn_mss() {  # COMMAND...: MSS values of handshakes from 10.1.10.11 seen on r-cloud eth3 (S = sensor, S. = ThingsBoard)
  docker rm -f p6-cap >/dev/null 2>&1
  docker run -d --name p6-cap --network "container:$(c r-cloud)" "$ATTACKER_IMG" tcpdump -i eth3 -nn -l 'tcp port 8883 and tcp[tcpflags] & tcp-syn != 0' >/dev/null; sleep 2
  "$@" > /tmp/p6-big 2>&1; sleep 1; docker stop -t 1 p6-cap >/dev/null
  docker logs p6-cap 2>/dev/null | grep -F '10.1.10.11' | sed -nE 's/.*Flags \[(S\.?)\].*mss ([0-9]+).*/\1=\2/p' | sort -u | xargs; docker rm -f p6-cap >/dev/null
}
test_mtu() {
  section "9. MTU: TLS + X.509 handshake and a 6000-byte message through the tunnel"
  all_on || fail "not all measures on"
  local mtu old m got; mtu="$(sh_node r-home 'cat /sys/class/net/wg0/mtu')"; old="$(sh_node r-home 'cat /sys/class/net/eth1/mtu')"
  m="$(syn_mss big_attr home-temperature 6000)"; got="$(cat /tmp/p6-big)"
  echo "    lab links MTU $old, tunnel wg0 MTU $mtu; MSS on r-cloud eth3: $m"
  [[ "$got" == 6000 ]] && pass "new TLS connection with X.509 login (home-temperature), 6000-byte message stored completely" || fail "large message: '$(head -c 200 /tmp/p6-big)'"
  [[ "$m" == *"S=$((mtu - 40))"* ]] && pass "MSS clamping on the tunnel: the sensor's MSS is $((mtu - 40)) (tunnel MTU $mtu - 40)" || fail "MSS: $m"
  on_node r-home ip link set eth1 mtu 1400; on_node r-isp1 ip link set eth1 mtu 1400
  echo "    L1 (r-home eth1 <-> r-isp1 eth1) set to MTU 1400; OSPF Full and routing again after $(wait_routing) s"
  wait_fresh 40
  local fr; fr="$( (timeout 12 docker run --rm --network "container:$(c r-home)" "$ATTACKER_IMG" tcpdump -i eth1 -nn -l 'udp port 51820 or (ip[6:2] & 0x1fff != 0)' 2>/dev/null > /tmp/p6-frag) & sleep 2
      m="$(syn_mss big_attr home-temperature 6000)"; echo "$m"; wait)"
  m="$(head -1 <<<"$fr")"; got="$(cat /tmp/p6-big)"
  local frags big; frags="$(grep -cE 'ip-proto-17|frag' /tmp/p6-frag)"; big="$(grep -oE 'length [0-9]+' /tmp/p6-frag | awk '{if ($2 > m) m = $2} END {print m+0}')"
  echo "    L1 at 1400: MSS on r-cloud eth3: $m; on r-home eth1: largest WireGuard packet $big bytes of UDP payload, $frags IP fragments (the 1480-byte packets are split for the 1400-byte link; WireGuard does not set DF)"
  [[ "$got" == 6000 ]] && pass "L1 at 1400: TLS + X.509 handshake and the 6000-byte message work through the tunnel" || fail "L1 at 1400: large message '$got'"
  on_node r-home ip link set eth1 mtu "$old"; on_node r-isp1 ip link set eth1 mtu "$old"
  echo "    L1 back to MTU $old; OSPF Full and routing again after $(wait_routing) s"
  tb_api DELETE "/api/plugins/telemetry/DEVICE/$(tb_device_id home-temperature)/CLIENT_SCOPE?keys=mtu_test" </dev/null >/dev/null 2>&1 || true
  rm -f /tmp/p6-frag /tmp/p6-big /tmp/p6-big.err
  wait_fresh 60 && pass "all 18 sensors fresh after the MTU test" || fail "sensors not fresh after the MTU test"
}

toggle_step() {  # MEASURE STATE EXPECTED_PORT: one switch while the sensors run
  local m=$1 st=$2 port=$3 s o d n bad="" delays ups span
  wait_fresh 60; s="$(ms)"
  o="$("security/$m.sh" "$st" 2>&1)"; echo "    security/$m.sh $st: $(tail -1 <<<"$o")"
  sleep 22
  for d in "${SENSORS[@]}"; do n="$(attempts_of "$d" "$s")"; [[ $n == 1 ]] || bad+="$d:$n "; done
  delays="$(for d in "${SENSORS[@]}"; do docker logs --since "$(iso "$s")" "$(c "$d")" 2>&1 | grep -o 'retry in [0-9.]*s' | grep -o '[0-9.]*'; done)"
  ups="$(for d in "${SENSORS[@]}"; do docker logs --since "$(iso "$s")" "$(c "$d")" 2>&1 | grep 'MQTT connection up' | head -1 | cut -c12-19; done)"
  span="$(awk -F: 'NF == 3 {t = $1*3600 + $2*60 + $3; if (mn == "" || t < mn) mn = t; if (t > mx) mx = t} END {print mx - mn}' <<<"$ups")"
  local a; read -r a _ <<<"$(conns_on "$port")"
  echo "      reconnects: $([[ -z $bad ]] && echo "1 per sensor" || echo "not 1: $bad"); retry delays $(sort -n <<<"$delays" | head -1)-$(sort -n <<<"$delays" | tail -1) s; new connections spread over ${span} s; $a of 18 on port $port"
  [[ -z "$bad" && "$a" == 18 ]] && awk 'NR==1 {mn=$1; mx=$1} {if ($1<mn) mn=$1; if ($1>mx) mx=$1} END {exit !(NR == 18 && mn >= 2 && mx <= 5)}' <<<"$delays" && [[ "$span" -ge 2 ]] \
    && pass "$m $st: exactly one reconnect per sensor, random 2-5 s delay, spread over ${span} s, all 18 on port $port" \
    || fail "$m $st: reconnects '$bad', delays $(wc -l <<<"$delays"), spread ${span}, on port $port: $a"
  o="$("security/$m.sh" "$st" 2>&1)"; [[ "$o" == *"(no change)"* ]] && pass "$m $st a second time: no change" || fail "$m $st again: $o"
}
test_toggles() {
  section "11. Toggles while the sensors run: one reconnect per sensor, no data loss"
  all_on || fail "not all measures on"
  local m o bad=""; for m in $NET_MEASURES $ENC_MEASURES; do o="$("security/$m.sh" on)"; [[ "$o" == *"(no change)"* ]] || bad+="[$o] "; done
  [[ -z "$bad" ]] && pass "all 12 measures on twice: second run reports 'no change'" || fail "second on: $bad"
  o="$(security/x509.sh on 2>&1)"; local s0; s0="$(ms)"; wait_fresh 60; s0="$(ms)"
  toggle_step x509 off 8883
  toggle_step mqtt-tls off 1883
  o="$(security/x509.sh on 2>&1)"; [[ $? != 0 && "$o" == *refused* ]] && pass "x509 on while mqtt-tls is off: refused ($o)" || fail "x509 on without TLS: $o"
  toggle_step mqtt-tls on 8883
  toggle_step x509 on 8883
  sleep 8
  local g; g="$(max_gap "$((s0 - 5000))" "$(ms)" "${SENSORS[@]}")"
  le "$g" 7 && pass "no data lost during the 4 switches: largest gap ${g} s in the stored data" || fail "largest gap ${g} s"
}

test_demos5() { section "10. Phase 5 demos 01-10 with all Phase 6 measures on"; all_on || fail "not all on"; run_demos 01 02 03 04 05 06 07 08 09 10; }
test_demos6() { section "10b. Phase 6 demos 11, 12, 14"; all_on || fail "not all on"; run_demos 11 12 14; }

test_redeploy() {
  section "12. Redeploy + attach + apply-state"
  containerlab deploy -t lab/iot.clab.yml --reconfigure >/tmp/p6-deploy.log 2>&1 && pass "lab redeployed" || fail "deploy failed: $(tail -3 /tmp/p6-deploy.log | xargs)"
  lab/attach-thingsboard.sh >/dev/null 2>&1 && pass "ThingsBoard attached" || fail "attach failed"
  local o; o="$(security/apply-state.sh 2>&1)" && pass "security/apply-state.sh: $(grep -c changed <<<"$o") measures applied" || fail "apply-state: $o"
  o="$(security/apply-state.sh --check)" && pass "state matches security/state.conf ($(grep -c '^ok' <<<"$o") of $(grep -c . <<<"$o"))" || fail "$(grep DIFF <<<"$o")"
  wait_fresh 120 && pass "all 18 sensors deliver again" || fail "sensors not fresh after the redeploy"
  sleep 5; local a; read -r a _ <<<"$(conns_on 8883)"; [[ $a == 18 ]] && pass "18 of 18 sensors on 8883 with X.509 after the redeploy" || fail "$a of 18 on 8883"
  local h; h="$(handshakes)"; [[ "$(awk '$2 < 180' <<<"$h" | wc -l)" == 3 ]] && pass "3 tunnels up after the redeploy" || fail "tunnels: $(xargs <<<"$h")"
}

test_resources() {
  section "13. Resources with everything on (Phase 5: used 1.8 GiB, available 2.0 GiB; ThingsBoard 907-918 MiB)"
  free -h | sed 's/^/    /'
  docker stats --no-stream --format '{{.Name}} {{.CPUPerc}} {{.MemUsage}}' | awk '
    /clab-iot-(home|factory|farm)-/ {n++; split($3,m,"MiB"); s += m[1]; next} {print "    " $0}
    END {printf "    18 sensors: total %.1f MiB\n", s}'
  echo "    ${F4_CPU:-ThingsBoard CPU during F4: run test failover first}" | sed 's/^ *ThingsBoard/    ThingsBoard/'
  pass "resources recorded"
}

F4_CPU=""
for t in ${ONLY:-pki tls_listener all_on downgrade x509 wireguard mtu toggles demos6 demos5 failover redeploy resources}; do "test_$t"; done
summary "Phase 6${ONLY:+ (only: $ONLY)}"
