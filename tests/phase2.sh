#!/usr/bin/env bash
# Phase 2 tests: ThingsBoard inside the lab (10.100.0.10/24 behind r-cloud).
#   (1. earlier phases: run by tests/run_all.sh, which runs this file last)
#   2. ThingsBoard healthy from the host (HTTP 200, scripts/test_telemetry.sh over 127.0.0.1)
#   3. inside ThingsBoard: eth1 10.100.0.10/24, route 10.0.0.0/8 via 10.100.0.1, default unchanged
#   4. OSPF: all routers know 10.100.0.0/24; r-cloud eth3 passive (no neighbour, no hellos)
#   5. ping 10.100.0.10 from the loopbacks of r-home, r-factory, r-farm
#   6. traceroute paths from the three site routers
#   7. MQTT through the lab from each site router's namespace, read back via REST,
#      with a capture on r-cloud eth3 proving the packets crossed it
#   8. PostgreSQL stays private (5432 closed on 10.100.0.10, Postgres Docker IP unreachable)
#   9. failover: L2 down during a ping from r-factory to 10.100.0.10
#  10. restart recovery: restart ThingsBoard, link gone, attach script, tests 3-7 again,
#      attach script a second time (idempotent)
#  11. resources (free -h, docker stats)
#
# Needs: ThingsBoard up, lab deployed, lab/attach-thingsboard.sh run.
# Usage: tests/phase2.sh               (~3 min, restarts ThingsBoard once)
#        RESTART=0 tests/phase2.sh     (skip test 10)
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_env
cd "$PROJECT_DIR"

TB=thingsboard
TB_IP=10.100.0.10
NETSHOOT=nicolaka/netshoot:v0.17
MOSQ=eclipse-mosquitto:2
c() { echo "clab-iot-$1"; }
declare -A LO=([r-home]=10.255.0.1 [r-factory]=10.255.0.2 [r-farm]=10.255.0.3
               [r-isp1]=10.255.0.11 [r-isp2]=10.255.0.12 [r-cloud]=10.255.0.21)
declare -A LINK_IP=([r-home]=10.0.0.1 [r-factory]=10.0.0.5 [r-farm]=10.0.0.13)
ROUTERS=(r-home r-factory r-farm r-isp1 r-isp2 r-cloud)
SITES=(r-home r-factory r-farm)

in_ns()  { local ns="$1"; shift; docker run --rm --network "container:$ns" "$NETSHOOT" "$@"; }
in_ns_cap() { local ns="$1"; shift; docker run --rm --network "container:$ns" --cap-add NET_RAW --cap-add NET_ADMIN "$NETSHOOT" "$@"; }
hops() {
  docker exec "$(c "$1")" traceroute -n -q 1 -w 1 -m 6 -s "${LO[$1]}" "$2" 2>/dev/null \
    | awk 'NR>1 {print $2}' | xargs
}
wait_path() {  # ROUTER DST "expected" TIMEOUT -> echoes path; 0 if matched
  local i got=""
  for ((i=0; i<$4; i++)); do got="$(hops "$1" "$2")"; [[ "$got" == "$3" ]] && break; sleep 1; done
  echo "$got"; [[ "$got" == "$3" ]]
}
http_code() { curl -s -o /dev/null -w '%{http_code}' "$TB_URL"; }
wait_tb_up() {  # HTTP 200 and MQTT accepting connections
  local i
  for ((i=0; i<90; i++)); do
    if [[ "$(http_code)" == 200 ]] && \
       docker run --rm --network host "$MOSQ" mosquitto_pub -h 127.0.0.1 -p 1883 -u "$TEST_DEVICE_TOKEN" \
         -t v1/devices/me/telemetry -m '{"tb_ready":1}' >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  return 1
}

JWT="$(tb_login)"
DEVICE_ID="$(tb_get "$JWT" "/api/tenant/devices?deviceName=$TEST_DEVICE_NAME" | jq -r '.id.id // empty')"
latest_temp() { tb_get "$JWT" "/api/plugins/telemetry/DEVICE/$DEVICE_ID/values/timeseries?keys=temperature" | jq -r '.temperature[0].value // empty'; }
TB_GW="$(docker network inspect thingsboard_default -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}')"

# ---------------------------------------------------------------------------
test_host_health() {
  section "2. ThingsBoard healthy from the host"
  local code; code="$(http_code)"
  [[ "$code" == 200 ]] && pass "http://localhost:8080 -> 200" || fail "http://localhost:8080 -> $code"
  local out
  if out="$(scripts/test_telemetry.sh 24.5 2>&1)"; then pass "test_telemetry.sh over 127.0.0.1: $(echo "$out" | tail -1)"
  else echo "$out" | sed 's/^/    /'; fail "test_telemetry.sh failed"; fi
}

test_tb_inside() {
  section "3. Inside ThingsBoard (via netshoot in its namespace)"
  local addr routes
  addr="$(in_ns "$TB" ip -4 -o addr show dev eth1 2>/dev/null | awk '{print $4}')"
  [[ "$addr" == "$TB_IP/24" ]] && pass "eth1 has $addr" || fail "eth1 has '${addr:-nothing}', expected $TB_IP/24"
  routes="$(in_ns "$TB" ip -4 route 2>/dev/null)"
  echo "$routes" | grep -q '^10.0.0.0/8 via 10.100.0.1 dev eth1' \
    && pass "route 10.0.0.0/8 via 10.100.0.1 dev eth1" || fail "route 10.0.0.0/8 via 10.100.0.1 missing"
  local def; def="$(echo "$routes" | grep '^default')"
  [[ "$def" == "default via $TB_GW dev eth0"* ]] && pass "default route unchanged: $def" \
                                                || fail "default route is '$def', expected via $TB_GW dev eth0"
  local n; n="$(echo "$routes" | grep -c .)"
  [[ "$n" -eq 4 ]] && pass "exactly 4 routes (default, docker /16, 10.100.0.0/24, 10.0.0.0/8)" \
                   || fail "$n routes in ThingsBoard: $(echo "$routes" | xargs)"
}

test_ospf() {
  section "4. OSPF knows the cloud subnet; r-cloud eth3 is passive"
  local r got
  for r in "${ROUTERS[@]}"; do
    got="$(docker exec "$(c "$r")" vtysh -c "show ip route 10.100.0.0/24" 2>/dev/null | grep -oE 'Known via "[a-z]+"' | head -1)"
    if [[ "$r" == r-cloud ]]; then
      [[ "$got" == 'Known via "connected"' ]] && pass "r-cloud: 10.100.0.0/24 connected" || fail "r-cloud: '$got'"
    else
      [[ "$got" == 'Known via "ospf"' ]] && pass "$r: 10.100.0.0/24 via OSPF" || fail "$r: '${got:-no route}'"
    fi
  done
  docker exec "$(c r-cloud)" vtysh -c "show ip ospf interface eth3" | grep -q "No Hellos (Passive interface)" \
    && pass "r-cloud eth3: OSPF passive (No Hellos)" || fail "r-cloud eth3 is not passive"
  docker exec "$(c r-cloud)" vtysh -c "show ip ospf neighbor" | grep -q "eth3" \
    && fail "r-cloud has an OSPF neighbour on eth3" || pass "r-cloud: no OSPF neighbour on eth3"
  local cnt
  cnt="$(in_ns_cap "$(c r-cloud)" timeout 5 tcpdump -i eth3 -nn -c 50 'ip proto 89' 2>/dev/null | grep -c OSPF)"
  [[ "$cnt" -eq 0 ]] && pass "tcpdump on r-cloud eth3 for 5 s (> 4 hello intervals): 0 OSPF packets" \
                     || fail "tcpdump saw $cnt OSPF packets on r-cloud eth3"
}

test_ping() {
  section "5. Ping ThingsBoard ($TB_IP) from site router loopbacks"
  local r
  for r in "${SITES[@]}"; do
    docker exec "$(c "$r")" ping -c 3 -i 0.2 -W 1 -I "${LO[$r]}" "$TB_IP" >/dev/null 2>&1 \
      && pass "$r (${LO[$r]}) -> $TB_IP" || fail "$r (${LO[$r]}) -> $TB_IP no reply"
  done
}

test_paths() {
  section "6. Paths to ThingsBoard"
  local got
  got="$(wait_path r-home "$TB_IP" "10.0.0.2 10.0.0.22 $TB_IP" 5)" \
    && pass "r-home:    r-isp1 -> r-cloud -> ThingsBoard ($got)" || fail "r-home: '$got'"
  got="$(wait_path r-farm "$TB_IP" "10.0.0.14 10.0.0.26 $TB_IP" 5)" \
    && pass "r-farm:    r-isp2 -> r-cloud -> ThingsBoard ($got)" || fail "r-farm: '$got'"
  got="$(wait_path r-factory "$TB_IP" "10.0.0.6 10.0.0.22 $TB_IP" 5)" \
    && pass "r-factory: prefers r-isp1 -> r-cloud -> ThingsBoard ($got)" || fail "r-factory: '$got'"
}

test_mqtt_lab() {
  section "7. MQTT through the lab to $TB_IP:1883, captured on r-cloud eth3"
  local cap; cap="$(mktemp)"
  docker run --rm --network "container:$(c r-cloud)" --cap-add NET_RAW --cap-add NET_ADMIN "$NETSHOOT" \
    timeout 25 tcpdump -i eth3 -nn -l "tcp port 1883" > "$cap" 2>/dev/null &
  local cap_pid=$!
  sleep 2
  local r val got i
  for r in "${SITES[@]}"; do
    val="$(awk -v s="$RANDOM" 'BEGIN{srand(s); printf "%.1f", 40 + rand()*9}')"
    if docker run --rm --network "container:$(c "$r")" "$MOSQ" mosquitto_pub -h "$TB_IP" -p 1883 -q 1 \
         -u "$TEST_DEVICE_TOKEN" -t v1/devices/me/telemetry -m "{\"temperature\": $val}" >/dev/null 2>&1; then
      got=""
      for i in 1 2 3 4 5 6 7 8; do got="$(latest_temp)"; [[ "$got" == "$val" ]] && break; sleep 1; done
      [[ "$got" == "$val" ]] && pass "$r -> $TB_IP:1883 published $val; REST API reads $got" \
                             || fail "$r: published $val, REST API reads '$got'"
    else
      fail "$r: mosquitto_pub to $TB_IP:1883 failed"
    fi
  done
  wait "$cap_pid" 2>/dev/null
  for r in "${SITES[@]}"; do
    local n; n="$(grep -c "IP ${LINK_IP[$r]}\.[0-9]* > $TB_IP\.1883" "$cap")"
    [[ "$n" -gt 0 ]] && pass "capture on r-cloud eth3: $n packets ${LINK_IP[$r]} ($r) -> $TB_IP:1883" \
                     || fail "capture on r-cloud eth3: no packets from ${LINK_IP[$r]} ($r)"
  done
  rm -f "$cap"
  scripts/test_telemetry.sh 24.5 >/dev/null 2>&1   # leave the dashboard value at 24.5
}

test_db_private() {
  section "8. PostgreSQL stays private (probes from r-home's namespace)"
  local pg_ip out
  pg_ip="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' thingsboard-postgres-1)"
  out="$(in_ns "$(c r-home)" nc -zv -w 3 "$TB_IP" 5432 2>&1)"
  echo "    nc -zv -w 3 $TB_IP 5432           -> $out"
  echo "$out" | grep -qi "refused" && pass "$TB_IP:5432 closed (connection refused: nothing listens there)" \
                                   || fail "$TB_IP:5432 not refused: $out"
  # Phase 2: the router had a management default route, so ping sent packets and got no
  # reply. From Phase 3 the router has no route at all: "Network unreachable". Both pass.
  out="$(in_ns "$(c r-home)" ping -c 2 -W 1 "$pg_ip" 2>&1 | grep -E 'packets transmitted|unreachable' | head -1)"
  echo "    ping -c 2 $pg_ip (Postgres Docker IP) -> $out"
  echo "$out" | grep -qE " 0 received|unreachable" && pass "Postgres Docker IP $pg_ip: no ping reply" \
                                      || fail "Postgres Docker IP $pg_ip answers ping: $out"
  out="$(in_ns "$(c r-home)" nc -zv -w 3 "$pg_ip" 5432 2>&1)"
  echo "    nc -zv -w 3 $pg_ip 5432           -> ${out:-<no output: timed out>}"
  echo "$out" | grep -qiE "open|succeeded" && fail "Postgres $pg_ip:5432 reachable from the lab" \
                                           || pass "Postgres $pg_ip:5432 not reachable from the lab"
  local route; route="$(docker exec "$(c r-home)" ip route get "$pg_ip" 2>&1 | head -1)"
  echo "    (r-home would send $pg_ip via: $route)"
  # INFO only (no PASS/FAIL): what a router can reach outside the lab path. In Phase 2 the
  # routers still had a management eth0 and 172.20.20.1:8080 answered; from Phase 3 no lab
  # node has one (tests/phase3.sh test 9 checks that), so these all fail.
  local tb_ip t mgmt_gw
  tb_ip="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$TB")"
  mgmt_gw="$(docker network inspect clab -f '{{range .IPAM.Config}}{{if .Gateway}}{{.Gateway}} {{end}}{{end}}' 2>/dev/null | awk '{print $1}')"
  mgmt_gw="${mgmt_gw:-172.20.20.1}"   # containerlab's default; the network may be absent (the smoke-test lab's destroy removes it)
  echo "    INFO probes from r-home's namespace (not pass/fail):"
  for t in "$mgmt_gw 8080 host-published UI via mgmt (Phase 2 path)" "$mgmt_gw 1883 host MQTT (bound to 127.0.0.1)" \
           "$tb_ip 8080 ThingsBoard Docker IP" "$TB_IP 8080 ThingsBoard UI through the lab"; do
    set -- $t
    printf '      %-18s %-40s -> %s\n' "$1:$2" "${*:3}" "$(in_ns "$(c r-home)" nc -zv -w 3 "$1" "$2" 2>&1 | tail -1 | sed 's/^nc: //')"
  done
}

test_failover() {
  section "9. Failover to the cloud: L2 down during ping r-factory -> $TB_IP"
  local count=100 tmp; tmp="$(mktemp)"
  # iputils ping from netshoot: BusyBox ping exits on "Network unreachable" (no default
  # route on routers since Phase 3) during the brief reroute; see tests/phase1.sh.
  docker run --rm --network "container:$(c r-factory)" "$NETSHOOT" \
    ping -i 0.2 -c "$count" -W 1 -I "${LO[r-factory]}" "$TB_IP" > "$tmp" 2>&1 &
  local pid=$!
  sleep 3
  docker exec "$(c r-factory)" ip link set eth1 down
  sleep 3
  local got
  got="$(wait_path r-factory "$TB_IP" "10.0.0.10 10.0.0.26 $TB_IP" 10)" \
    && pass "during L2 down: r-factory -> r-isp2 -> r-cloud ($got)" || fail "during L2 down: '$got'"
  docker exec "$(c r-factory)" ip link set eth1 up
  got="$(wait_path r-factory "$TB_IP" "10.0.0.6 10.0.0.22 $TB_IP" 20)" \
    && pass "after restore: back to r-isp1 ($got)" || fail "after restore: '$got'"
  wait "$pid"
  local stats recv maxgap
  stats="$(grep -o 'icmp_seq=[0-9]*' "$tmp" | cut -d= -f2 | awk '{print $1-1}' | sort -n | awk -v n="$count" '
      BEGIN{prev=-1; m=0} {g=$1-prev-1; if(g>m)m=g; prev=$1; r++} END{g=n-1-prev; if(g>m)m=g; print r+0, m}')"
  rm -f "$tmp"
  read -r recv maxgap <<<"$stats"
  local outage; outage="$(awk -v g="$maxgap" 'BEGIN{printf "%.1f", g*0.2}')"
  awk -v o="$outage" 'BEGIN{exit !(o<=5.0)}' \
    && pass "outage ${outage} s (lost $((count-recv)) of $count pings at 0.2 s)" \
    || fail "outage ${outage} s (lost $((count-recv)) of $count) > 5 s"
}

test_restart() {
  section "10. Restart recovery"
  docker restart "$TB" >/dev/null
  if wait_tb_up; then pass "ThingsBoard back up after restart (HTTP 200 + MQTT)"; else fail "ThingsBoard not up after 180 s"; return; fi
  in_ns "$TB" ip link show eth1 >/dev/null 2>&1 \
    && fail "ThingsBoard still has eth1 after restart" || pass "lab link gone after restart (no eth1 in ThingsBoard)"
  docker exec "$(c r-cloud)" ip link show eth3 >/dev/null 2>&1 \
    && fail "r-cloud still has eth3" || pass "r-cloud eth3 gone too (veth pairs die together)"
  local out
  out="$(lab/attach-thingsboard.sh 2>&1)" && pass "attach-thingsboard.sh (1st run) OK" || fail "attach-thingsboard.sh failed"
  echo "$out" | sed 's/^/    /'
  sleep 3                                   # let OSPF re-advertise 10.100.0.0/24
  test_tb_inside; test_ospf; test_ping; test_paths; test_mqtt_lab
  section "10b. attach-thingsboard.sh 2nd run (idempotent)"
  out="$(lab/attach-thingsboard.sh 2>&1)"; local rc=$?
  echo "$out" | sed 's/^/    /'
  if [[ $rc -eq 0 ]] && ! echo "$out" | grep -qE "created|added|set$|applied|removing"; then
    pass "2nd run changed nothing and exited 0"
  else
    fail "2nd run changed something or failed (rc=$rc)"
  fi
}

test_resources() {
  section "11. Resources (ThingsBoard + lab running)"
  free -h | sed 's/^/    /'
  docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}' | sed 's/^/    /'
  pass "resources recorded"
}

test_host_health
test_tb_inside
test_ospf
test_ping
test_paths
test_mqtt_lab
test_db_private
test_failover
if [[ "${RESTART:-1}" == 1 ]]; then test_restart; else section "10. Restart recovery skipped (RESTART=0)"; fi
test_resources

summary "Phase 2"
