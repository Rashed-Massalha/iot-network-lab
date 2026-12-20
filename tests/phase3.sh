#!/usr/bin/env bash
# Phase 3 tests: site LANs (switches, VLANs, sensors), router-on-a-stick, no management network.
#   (1. earlier phases: run by tests/run_all.sh before this file)
#   2. 3 switches + 18 sensors running; no lab node has a management interface
#   3. switch VLAN tables (access ports untagged in one VLAN, trunk 10/20/30 tagged, no VLAN 1)
#   4. every sensor pings its gateway
#   5. same VLAN, same site: direct at layer 2 (reply TTL 64, not decremented)
#   6. different VLANs, same site: routed by the site router (reply TTL 63)
#   7. every sensor reaches ThingsBoard: ping 10.100.0.10 + MQTT publish, read back via REST
#   8. traceroute from one sensor per site: gateway -> ISP -> r-cloud -> ThingsBoard
#   9. back door closed: no lab node reaches the host (172.20.20.1, Tailscale IP, :8080)
#  10. failover: L2 down during a ping from factory-vibration to 10.100.0.10
#  11. resources
#
# Needs: ThingsBoard up, lab deployed, lab/attach-thingsboard.sh run.
# Usage: tests/phase3.sh            (~2 min)
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_env
cd "$PROJECT_DIR"

TB_IP=10.100.0.10
NETSHOOT=nicolaka/netshoot:v0.17
c() { echo "clab-iot-$1"; }

# Sensor table: node site-number vlan host   (IP = 10.<site>.<vlan>.<host>, gateway .1)
SENSORS=(
  "home-temperature 1 10 11"  "home-humidity 1 10 12"   "home-front-door 1 20 11"
  "home-garage-door 1 20 12"  "home-lights 1 30 11"     "home-power-meter 1 30 12"
  "factory-vibration 2 10 11" "factory-motor-temp 2 10 12" "factory-pressure 2 20 11"
  "factory-flow 2 20 12"      "factory-gas-leak 2 30 11" "factory-smoke 2 30 12"
  "farm-moisture 3 10 11"     "farm-soil-ph 3 10 12"     "farm-humidity 3 20 11"
  "farm-wind-speed 3 20 12"   "farm-tank-level 3 30 11"  "farm-water-flow 3 30 12"
)
SWITCHES=(sw-home sw-factory sw-farm)
ROUTERS=(r-home r-factory r-farm r-isp1 r-isp2 r-cloud)
declare -A IFACES=(
  [r-home]="eth1 eth2 eth2.10 eth2.20 eth2.30 lo"
  [r-factory]="eth1 eth2 eth3 eth3.10 eth3.20 eth3.30 lo"
  [r-farm]="eth1 eth2 eth2.10 eth2.20 eth2.30 lo"
  [r-isp1]="eth1 eth2 eth3 eth4 lo" [r-isp2]="eth1 eth2 eth3 eth4 lo" [r-cloud]="eth1 eth2 eth3 lo"
  [switch]="br0 eth1 eth2 eth3 eth4 eth5 eth6 eth7 lo" [sensor]="eth1 lo"
  [sw-home]="br0 eth1 eth2 eth3 eth4 eth5 eth6 eth7 eth8 lo"   # eth8: spare port, rogue-home (Phase 5)
)
ip_of()  { local n s v h; read -r n s v h <<<"$1"; echo "10.$s.$v.$h"; }
gw_of()  { local n s v h; read -r n s v h <<<"$1"; echo "10.$s.$v.1"; }
name_of(){ echo "${1%% *}"; }
find_sensor() { local x; for x in "${SENSORS[@]}"; do [[ "$x" == "$1 "* ]] && { echo "$x"; return; }; done; }
reply_ttl() {  # NODE DST -> TTL of the first echo reply (empty if none)
  docker exec "$(c "$1")" ping -c 2 -W 1 "$2" 2>/dev/null | grep -o 'ttl=[0-9]*' | head -1 | cut -d= -f2
}
hops() {  # NODE DST -> hop addresses
  docker exec "$(c "$1")" traceroute -n -q 1 -w 1 -m 6 "$2" 2>/dev/null | awk 'NR>1 {print $2}' | xargs
}
wait_path() {  # NODE DST "expected" TIMEOUT -> echoes path; 0 if matched
  local i got=""
  for ((i=0; i<$4; i++)); do got="$(hops "$1" "$2")"; [[ "$got" == "$3" ]] && break; sleep 1; done
  echo "$got"; [[ "$got" == "$3" ]]
}

JWT="$(tb_login)"
DEVICE_ID="$(tb_get "$JWT" "/api/tenant/devices?deviceName=$TEST_DEVICE_NAME" | jq -r '.id.id // empty')"
latest_temp() { tb_get "$JWT" "/api/plugins/telemetry/DEVICE/$DEVICE_ID/values/timeseries?keys=temperature" | jq -r '.temperature[0].value // empty'; }

# ---------------------------------------------------------------------------
test_nodes() {
  section "2. Nodes running, no management interfaces"
  local x n st cnt=0
  for n in "${SWITCHES[@]}"; do
    st="$(docker inspect -f '{{.State.Running}}' "$(c "$n")" 2>/dev/null)"; [[ "$st" == true ]] && ((cnt++))
  done
  [[ $cnt -eq 3 ]] && pass "3 of 3 switches running" || fail "$cnt of 3 switches running"
  cnt=0
  for x in "${SENSORS[@]}"; do
    st="$(docker inspect -f '{{.State.Running}}' "$(c "$(name_of "$x")")" 2>/dev/null)"; [[ "$st" == true ]] && ((cnt++))
  done
  [[ $cnt -eq 18 ]] && pass "18 of 18 sensors running" || fail "$cnt of 18 sensors running"

  local bad=() mode ifs want node kind
  for node in "${ROUTERS[@]}" "${SWITCHES[@]}" rogue-home $(for x in "${SENSORS[@]}"; do name_of "$x"; done); do
    case "$node" in r-*|sw-home) kind="$node";; sw-*) kind=switch;; *) kind=sensor;; esac
    mode="$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$(c "$node")")"
    ifs="$(docker exec "$(c "$node")" ls /sys/class/net | sort | xargs)"
    want="$(echo "${IFACES[$kind]}" | tr ' ' '\n' | sort | xargs)"
    [[ "$mode" == none && "$ifs" == "$want" ]] || bad+=("$node(mode=$mode ifs=$ifs)")
  done
  [[ ${#bad[@]} -eq 0 ]] \
    && pass "28 lab nodes: Docker network mode 'none', only lo + data interfaces (no eth0)" \
    || fail "nodes with a management interface or unexpected interfaces: ${bad[*]}"
  local defr=()
  for node in "${ROUTERS[@]}"; do
    docker exec "$(c "$node")" ip route show default | grep -q . && defr+=("$node")
  done
  [[ ${#defr[@]} -eq 0 ]] && pass "no router has a default route (nothing points out of the lab)" \
                          || fail "routers with a default route: ${defr[*]}"
}

test_vlans() {
  section "3. Switch VLAN tables (bridge vlan show)"
  local want="eth1:10PU eth2:10PU eth3:20PU eth4:20PU eth5:30PU eth6:30PU eth7:10,20,30" sw got
  local base="$want"
  for sw in "${SWITCHES[@]}"; do
    want="$base"; [[ $sw == sw-home ]] && want+=" eth8:30PU"   # spare port, dead-vlan off (Phase 5)
    got="$(docker exec "$(c "$sw")" bridge -j vlan show | jq -r '.[] | select((.vlans|length)>0) |
      "\(.ifname):" + ([.vlans[] | "\(.vlan)" + (if ((.flags//[])|index("PVID")) != null then "P" else "" end)
                                       + (if ((.flags//[])|index("Egress Untagged")) != null then "U" else "" end)] | join(","))' | sort | xargs)"
    [[ "$got" == "$want" ]] && pass "$sw: $got  (P = PVID, U = untagged; no VLAN 1)" \
                            || fail "$sw: '$got', expected '$want'"
  done
}

test_gateways() {
  section "4. Every sensor pings its gateway"
  local x bad=()
  for x in "${SENSORS[@]}"; do
    docker exec "$(c "$(name_of "$x")")" ping -c 2 -W 1 "$(gw_of "$x")" >/dev/null 2>&1 || bad+=("$(name_of "$x")")
  done
  [[ ${#bad[@]} -eq 0 ]] && pass "18 of 18 sensors reach their VLAN gateway" || fail "no gateway reply: ${bad[*]}"
}

test_same_vlan() {
  section "5. Same VLAN, same site: direct at layer 2 (reply TTL 64)"
  local i a b ttl
  for ((i=0; i<18; i+=2)); do
    a="${SENSORS[$i]}"; b="${SENSORS[$((i+1))]}"
    ttl="$(reply_ttl "$(name_of "$a")" "$(ip_of "$b")")"
    [[ "$ttl" == 64 ]] && pass "$(name_of "$a") -> $(name_of "$b") ($(ip_of "$b")): TTL 64" \
                       || fail "$(name_of "$a") -> $(name_of "$b"): TTL '${ttl:-no reply}', expected 64"
  done
}

test_inter_vlan() {
  section "6. Different VLANs, same site: routed (reply TTL 63)"
  local site from to a b ttl
  for site in home factory farm; do
    for pair in "0 2" "2 4" "4 0"; do       # VLAN 10->20, 20->30, 30->10
      read -r from to <<<"$pair"
      local base; case $site in home) base=0;; factory) base=6;; farm) base=12;; esac
      a="${SENSORS[$((base+from))]}"; b="${SENSORS[$((base+to))]}"
      ttl="$(reply_ttl "$(name_of "$a")" "$(ip_of "$b")")"
      [[ "$ttl" == 63 ]] && pass "$(name_of "$a") -> $(name_of "$b") ($(ip_of "$b")): TTL 63 (one router hop)" \
                         || fail "$(name_of "$a") -> $(name_of "$b"): TTL '${ttl:-no reply}', expected 63"
    done
  done
}

test_thingsboard() {
  section "7. Every sensor reaches ThingsBoard ($TB_IP): ping + MQTT"
  local x n bad=()
  for x in "${SENSORS[@]}"; do
    docker exec "$(c "$(name_of "$x")")" ping -c 2 -W 1 "$TB_IP" >/dev/null 2>&1 || bad+=("$(name_of "$x")")
  done
  [[ ${#bad[@]} -eq 0 ]] && pass "18 of 18 sensors ping $TB_IP" || fail "no reply from $TB_IP: ${bad[*]}"
  local val got i pub_bad=() read_bad=()
  for x in "${SENSORS[@]}"; do
    n="$(name_of "$x")"
    val="$(awk -v s="$RANDOM" 'BEGIN{srand(s); printf "%.1f", 50 + rand()*9}')"
    # token passed through the environment (not on a command line), never printed
    if T="$TEST_DEVICE_TOKEN" docker exec -e T "$(c "$n")" sh -c \
         "mosquitto_pub -h $TB_IP -p 1883 -q 1 -u \"\$T\" -t v1/devices/me/telemetry -m '{\"temperature\": $val}'" >/dev/null 2>&1; then
      got=""; for i in 1 2 3 4 5 6; do got="$(latest_temp)"; [[ "$got" == "$val" ]] && break; sleep 0.5; done
      [[ "$got" == "$val" ]] || read_bad+=("$n(sent $val, read '$got')")
    else
      pub_bad+=("$n")
    fi
  done
  [[ ${#pub_bad[@]} -eq 0 ]] && pass "18 of 18 sensors: MQTT connect + publish to $TB_IP:1883 accepted" \
                             || fail "MQTT publish failed: ${pub_bad[*]}"
  [[ ${#read_bad[@]} -eq 0 ]] && pass "18 of 18 values read back through the REST API" \
                              || fail "values not read back: ${read_bad[*]}"
  scripts/test_telemetry.sh 24.5 >/dev/null 2>&1   # leave the dashboard value at 24.5
}

test_paths() {
  section "8. Paths from the sites to ThingsBoard"
  local got
  got="$(wait_path home-temperature "$TB_IP" "10.1.10.1 10.0.0.2 10.0.0.22 $TB_IP" 5)" \
    && pass "home-temperature:  r-home -> r-isp1 -> r-cloud -> ThingsBoard ($got)" || fail "home-temperature: '$got'"
  got="$(wait_path factory-vibration "$TB_IP" "10.2.10.1 10.0.0.6 10.0.0.22 $TB_IP" 5)" \
    && pass "factory-vibration: r-factory -> r-isp1 -> r-cloud -> ThingsBoard ($got)" || fail "factory-vibration: '$got'"
  got="$(wait_path farm-moisture "$TB_IP" "10.3.10.1 10.0.0.14 10.0.0.26 $TB_IP" 5)" \
    && pass "farm-moisture:     r-farm -> r-isp2 -> r-cloud -> ThingsBoard ($got)" || fail "farm-moisture: '$got'"
}

test_back_door() {
  section "9. Management back door closed (probes from inside lab namespaces)"
  local mgmt_gw ts_ip node t out bad
  # The containerlab management network: deploy creates it (empty), but the base smoke-test
  # lab's destroy removes it, so it may be absent. Either way no lab node may be attached.
  # Probe its default gateway address anyway (172.20.20.1).
  local mgmt_users
  if docker network inspect clab >/dev/null 2>&1; then
    mgmt_users="$(docker network inspect clab -f '{{range .Containers}}{{.Name}} {{end}}' | xargs)"
    [[ -z "$mgmt_users" ]] && pass "management network 'clab' exists but no container is attached" \
                           || fail "containers on the management network: $mgmt_users"
  else
    pass "management network 'clab' does not exist (removed by the smoke-test lab's destroy)"
  fi
  mgmt_gw="$(docker network inspect clab -f '{{range .IPAM.Config}}{{if .Gateway}}{{.Gateway}} {{end}}{{end}}' 2>/dev/null | awk '{print $1}')"
  mgmt_gw="${mgmt_gw:-172.20.20.1}"
  ts_ip="$(ip -4 -o addr show tailscale0 2>/dev/null | awk '{print $4}' | cut -d/ -f1)"
  [[ -n "$ts_ip" ]] || ts_ip="<no tailscale0>"
  for node in home-temperature "${ROUTERS[@]}"; do
    bad=()
    for t in "ping $mgmt_gw" "tcp $mgmt_gw 8080" "ping $ts_ip" "tcp $ts_ip 8080"; do
      set -- $t
      if [[ $1 == ping ]]; then
        out="$(docker run --rm --network "container:$(c "$node")" "$NETSHOOT" ping -c 1 -W 1 "$2" 2>&1)"
        echo "$out" | grep -q " 1 received" && bad+=("ping $2 answered")
      else
        out="$(docker run --rm --network "container:$(c "$node")" "$NETSHOOT" nc -zv -w 2 "$2" "$3" 2>&1)"
        echo "$out" | grep -qiE "succeeded|open" && bad+=("$2:$3 open")
      fi
    done
    [[ ${#bad[@]} -eq 0 ]] \
      && pass "$node: mgmt gateway, Tailscale IP and :8080 on both unreachable ($(echo "$out" | tail -1 | sed "s/^nc: //; s/$ts_ip/<TAILSCALE_IP>/g"))" \
      || fail "$node: $(echo "${bad[*]}" | sed "s/$ts_ip/<TAILSCALE_IP>/g")"
  done
}

test_failover() {
  section "10. Failover with sensors: L2 down during ping factory-vibration -> $TB_IP"
  local count=100 tmp; tmp="$(mktemp)"
  docker exec "$(c factory-vibration)" ping -i 0.2 -c "$count" -W 1 "$TB_IP" > "$tmp" 2>&1 &
  local pid=$!
  sleep 3
  docker exec "$(c r-factory)" ip link set eth1 down
  sleep 3
  local got
  got="$(wait_path factory-vibration "$TB_IP" "10.2.10.1 10.0.0.10 10.0.0.26 $TB_IP" 10)" \
    && pass "during L2 down: r-factory -> r-isp2 -> r-cloud ($got)" || fail "during L2 down: '$got'"
  docker exec "$(c r-factory)" ip link set eth1 up
  got="$(wait_path factory-vibration "$TB_IP" "10.2.10.1 10.0.0.6 10.0.0.22 $TB_IP" 20)" \
    && pass "after restore: back to r-isp1 ($got)" || fail "after restore: '$got'"
  wait "$pid"
  local stats recv maxgap
  stats="$(grep -o 'seq=[0-9]*' "$tmp" | cut -d= -f2 | sort -n | awk -v n="$count" '
      BEGIN{prev=-1; m=0} {g=$1-prev-1; if(g>m)m=g; prev=$1; r++} END{g=n-1-prev; if(g>m)m=g; print r+0, m}')"
  rm -f "$tmp"
  read -r recv maxgap <<<"$stats"
  local outage; outage="$(awk -v g="$maxgap" 'BEGIN{printf "%.1f", g*0.2}')"
  awk -v o="$outage" 'BEGIN{exit !(o<=5.0)}' \
    && pass "outage ${outage} s (lost $((count-recv)) of $count pings at 0.2 s)" \
    || fail "outage ${outage} s (lost $((count-recv)) of $count) > 5 s"
}

test_resources() {
  section "11. Resources (ThingsBoard + full lab running)"
  free -h | sed 's/^/    /'
  docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}' | sed 's/^/    /'
  local n; n="$(docker ps --filter label=containerlab=iot -q | wc -l)"
  echo "    lab containers: $n"
  pass "resources recorded"
}

test_nodes
test_vlans
test_gateways
test_same_vlan
test_inter_vlan
test_thingsboard
test_paths
test_back_door
test_failover
test_resources

summary "Phase 3"
