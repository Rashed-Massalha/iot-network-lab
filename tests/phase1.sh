#!/usr/bin/env bash
# Phase 1 tests: core routed network (6 FRR routers, 7 links, OSPF area 0).
#   1. all 6 router containers running
#   2. OSPF neighbours FULL, expected count per router
#   3. every router pings every other router's loopback (sourced from its own loopback)
#   4. normal paths follow the OSPF costs (traceroute site loopback -> r-cloud loopback)
#   5. F1: L2 (r-factory - r-isp1) fails  -> Factory moves to ISP 2, then back
#   6. F2: L6 (r-isp1 - r-cloud) fails    -> Home moves over the L5 backup, then back
# F1 and F2 each run twice:
#   "link down": the interface is set down with `ip link` (both ends see it at once)
#   "silent":    100% packet loss with tc netem on both ends, link stays up, so only
#                the OSPF dead interval (4 s) can detect it - the case the timers are for
# The outage is measured with a ping every 0.2 s: outage = longest run of lost replies x 0.2 s.
#
# Needs the lab running: containerlab deploy -t lab/iot.clab.yml
# Usage: tests/phase1.sh            (all tests, ~3 min)
#        FAILOVER=0 tests/phase1.sh (skip tests 5 and 6)
set -uo pipefail
. "$(dirname "$0")/lib.sh"

LAB=iot
ROUTERS=(r-home r-factory r-farm r-isp1 r-isp2 r-cloud)
declare -A LO=([r-home]=10.255.0.1 [r-factory]=10.255.0.2 [r-farm]=10.255.0.3
               [r-isp1]=10.255.0.11 [r-isp2]=10.255.0.12 [r-cloud]=10.255.0.21)
# 1 per link: r-isp1 and r-isp2 have 4 links each (L1,L2,L5,L6 / L3,L4,L5,L7)
declare -A NBRS=([r-home]=1 [r-factory]=2 [r-farm]=1 [r-isp1]=4 [r-isp2]=4 [r-cloud]=2)
MAX_OUTAGE="${MAX_OUTAGE:-5.0}"   # seconds; plan expects about 1-4 s
INTERVAL=0.2
RESULTS_FILE="${RESULTS_FILE:-/tmp/phase1-failover-results.txt}"

c() { echo "clab-$LAB-$1"; }
vt() { docker exec "$(c "$1")" vtysh -c "$2"; }
full_count() { vt "$1" "show ip ospf neighbor" 2>/dev/null | grep -c "Full/"; }
# hops SRC_ROUTER DST_IP -> space-separated hop list (traceroute from the router's loopback)
hops() {
  docker exec "$(c "$1")" traceroute -n -q 1 -w 1 -m 6 -s "${LO[$1]}" "$2" 2>/dev/null \
    | awk 'NR>1 {print $2}' | xargs
}
wait_path() {  # wait_path ROUTER DST "expected hops" TIMEOUT_S -> echoes last path, 0 if it matched
  local i got=""
  for ((i=0; i<$4; i++)); do
    got="$(hops "$1" "$2")"
    [[ "$got" == "$3" ]] && break
    sleep 1
  done
  echo "$got"
  [[ "$got" == "$3" ]]
}
wait_full() {  # wait_full ROUTER COUNT TIMEOUT_S
  local i
  for ((i=0; i<$3*5; i++)); do
    [[ "$(full_count "$1")" -eq "$2" ]] && return 0
    sleep 0.2
  done
  return 1
}

section "1. Router containers running"
for r in "${ROUTERS[@]}"; do
  state="$(docker inspect -f '{{.State.Status}}' "$(c "$r")" 2>/dev/null || echo missing)"
  [[ "$state" == running ]] && pass "$r running" || fail "$r is $state"
done

section "2. OSPF neighbours FULL"
for r in "${ROUTERS[@]}"; do
  wait_full "$r" "${NBRS[$r]}" 15
  n="$(full_count "$r")"
  [[ "$n" -eq "${NBRS[$r]}" ]] && pass "$r: $n FULL (expected ${NBRS[$r]})" \
                               || fail "$r: $n FULL (expected ${NBRS[$r]})"
done

section "3. Loopback-to-loopback reachability (30 pairs)"
bad=0
for a in "${ROUTERS[@]}"; do
  for b in "${ROUTERS[@]}"; do
    [[ "$a" == "$b" ]] && continue
    if ! docker exec "$(c "$a")" ping -c 2 -i 0.2 -W 1 -I "${LO[$a]}" "${LO[$b]}" >/dev/null 2>&1; then
      echo "    no reply: $a (${LO[$a]}) -> $b (${LO[$b]})"; bad=$((bad+1))
    fi
  done
done
[[ $bad -eq 0 ]] && pass "all 30 loopback pairs reachable" || fail "$bad of 30 loopback pairs unreachable"

section "4. Normal paths to r-cloud (10.255.0.21) follow the costs"
expect_path() {  # expect_path ROUTER "expected hops" "description"
  local got; got="$(hops "$1" "${LO[r-cloud]}")"
  [[ "$got" == "$2" ]] && pass "$3: $got" || fail "$3: got '$got', expected '$2'"
}
expect_path r-home    "10.0.0.2 10.255.0.21"  "Home    -> ISP 1 -> cloud"
expect_path r-factory "10.0.0.6 10.255.0.21"  "Factory -> ISP 1 -> cloud (cost 20 < 30)"
expect_path r-farm    "10.0.0.14 10.255.0.21" "Farm    -> ISP 2 -> cloud"

# ---------------------------------------------------------------------------
# failover NAME SRC_ROUTER MODE  A_ROUTER A_IF  B_ROUTER B_IF  "normal hops" "failover hops"
failover() {
  local name="$1" src="$2" mode="$3" ra="$4" ia="$5" rb="$6" ib="$7" normal="$8" alt="$9"
  local count=150 tmp; tmp="$(mktemp)"
  echo "  -- $name ($mode): ping every ${INTERVAL}s from $src ${LO[$src]} to r-cloud ${LO[r-cloud]}"

  # iputils ping (netshoot in the router's namespace), not the router's BusyBox ping: since
  # Phase 3 the routers have no default route, and BusyBox ping exits on the first
  # "sendto: Network unreachable" during the split second OSPF needs to reroute.
  docker run --rm --network "container:$(c "$src")" nicolaka/netshoot:v0.17 \
    ping -i "$INTERVAL" -c "$count" -W 1 -I "${LO[$src]}" "${LO[r-cloud]}" > "$tmp" 2>&1 &
  local pid=$!
  sleep 3

  if [[ "$mode" == "link down" ]]; then
    docker exec "$(c "$ra")" ip link set "$ia" down
  else
    docker exec "$(c "$ra")" tc qdisc add dev "$ia" root netem loss 100%
    docker exec "$(c "$rb")" tc qdisc add dev "$ib" root netem loss 100%
  fi
  sleep 5                                  # > dead interval (4 s); then poll for the new path
  local got
  if got="$(wait_path "$src" "${LO[r-cloud]}" "$alt" 10)"; then
    pass "$name ($mode): rerouted via $got"
  else
    fail "$name ($mode): path during failure '$got', expected '$alt'"
  fi

  if [[ "$mode" == "link down" ]]; then
    docker exec "$(c "$ra")" ip link set "$ia" up
  else
    docker exec "$(c "$ra")" tc qdisc del dev "$ia" root
    docker exec "$(c "$rb")" tc qdisc del dev "$ib" root
  fi
  wait_full "$ra" "${NBRS[$ra]}" 20 && wait_full "$rb" "${NBRS[$rb]}" 20
  # SPF back-off can delay the switch back by a few seconds after several changes: poll
  if got="$(wait_path "$src" "${LO[r-cloud]}" "$normal" 15)"; then
    pass "$name ($mode): path back to normal ($got)"
  else
    fail "$name ($mode): path after restore '$got', expected '$normal'"
  fi

  wait "$pid"
  # Longest run of missing sequence numbers (iputils icmp_seq starts at 1; shifted to 0)
  local stats
  stats="$(grep -o 'icmp_seq=[0-9]*' "$tmp" | cut -d= -f2 | awk '{print $1-1}' | sort -n | awk -v n="$count" '
      BEGIN { prev=-1; maxgap=0; gaps="" }
      { g=$1-prev-1; if (g>0) { gaps=gaps g " "; if (g>maxgap) maxgap=g }; prev=$1; recv++ }
      END { g=n-1-prev; if (g>0) { gaps=gaps g " "; if (g>maxgap) maxgap=g }
            printf "%d %d %s", recv, maxgap, gaps }')"
  rm -f "$tmp"
  local recv maxgap gaps
  read -r recv maxgap gaps <<<"$stats"
  local outage; outage="$(awk -v g="$maxgap" -v i="$INTERVAL" 'BEGIN{printf "%.1f", g*i}')"
  local lost=$((count - recv))
  local line="$name ($mode): longest outage ${outage} s; lost $lost of $count pings; loss runs: ${gaps:-none}"
  echo "$line" >> "$RESULTS_FILE"
  if awk -v o="$outage" -v m="$MAX_OUTAGE" 'BEGIN{exit !(o<=m)}'; then
    pass "$line"
  else
    fail "$line (limit ${MAX_OUTAGE} s)"
  fi
}

if [[ "${FAILOVER:-1}" == 1 ]]; then
  : > "$RESULTS_FILE"
  section "5. Failover F1: L2 (r-factory eth1 - r-isp1 eth2) fails"
  for mode in "link down" "silent"; do
    failover F1 r-factory "$mode" r-factory eth1 r-isp1 eth2 \
      "10.0.0.6 10.255.0.21" "10.0.0.10 10.255.0.21"
  done

  section "6. Failover F2: L6 (r-isp1 eth4 - r-cloud eth1) fails"
  for mode in "link down" "silent"; do
    failover F2 r-home "$mode" r-isp1 eth4 r-cloud eth1 \
      "10.0.0.2 10.255.0.21" "10.0.0.2 10.0.0.18 10.255.0.21"
  done
  echo; echo "Failover measurements (also in $RESULTS_FILE):"; sed 's/^/  /' "$RESULTS_FILE"
else
  section "5-6. Failover tests skipped (FAILOVER=0)"
fi

summary "Phase 1"
