#!/usr/bin/env bash
# Demo 05, ospf-auth + ospf-passive: a rogue router at Home steals ThingsBoard's address.
# Usage: demos/05-rogue-router.sh [--quiet]
. "$(dirname "$0")/lib.sh"
MP="$(mqtt_port)"      # MQTT port the sensors use: 1883, or 8883 while mqtt-tls is on (Phase 6)
title "a rogue router hijacks the telemetry"
R=rogue-home
HOME_DEVS=(); for d in "${DEVS[@]}"; do [[ $d == home-* ]] && HOME_DEVS+=("$d"); done
rogue_stop() { on_node $R sh -c 'pkill ospfd; pkill zebra; sleep 0.5; ip addr flush dev eth1; ip addr del 10.100.0.10/32 dev lo' 2>/dev/null; }
rogue_start() { on_node $R sh -c 'ip addr flush dev eth1; ip addr add 10.1.30.66/24 dev eth1; ip addr replace 10.100.0.10/32 dev lo; ip link set eth1 up; echo 1 > /proc/sys/net/ipv4/ip_forward
  mkdir -p /run/frr /var/log; chown frr:frr /run/frr; : > /etc/frr/vtysh.conf
  /usr/lib/frr/zebra -d -A 127.0.0.1; /usr/lib/frr/ospfd -d -A 127.0.0.1; sleep 1; vtysh -f /config/rogue-frr.conf' >/dev/null 2>&1; on_node $R vtysh -c "show running-config" | grep -q "ospf router-id 10.1.30.66"; }
cleanup_demo() { rogue_stop; }
neighbor() { on_node r-home vtysh -c "show ip ospf neighbor" | grep '^10\.1\.30\.66 '; }
route32()  { on_node "$1" ip route show 10.100.0.10; }
wait_for() { local i t=$1; shift; for ((i=0; i<t; i++)); do "$@" && { echo "$i"; return 0; }; sleep 1; done; echo "$t"; return 1; }
is_full()  { neighbor | grep -q Full; }
hijacked() { [[ "$(route32 r-home)" == *"via 10.1.30.66"* ]]; }
no_neigh() { ! neighbor | grep -q .; }
no_route() { [[ -z "$(route32 r-home)" ]]; }

say "The attacker's device in VLAN 30 runs router software. OSPF believes anyone who speaks it, and the rogue claims: 'ThingsBoard, 10.100.0.10, is here.' OSPF passes that on to every router, even r-cloud."
need dead-vlan=off vlan-acl=off ospf-passive=off ospf-auth=off
rogue_start
t="$(wait_for 60 is_full)" && pass "BEFORE: r-home accepts the rogue as OSPF neighbour (after $t s)" || fail "BEFORE: no adjacency after 60 s"
neighbor | show
t="$(wait_for 15 hijacked)" && pass "BEFORE: r-home now routes 10.100.0.10 to the rogue (a /32 beats the real /24)" || fail "BEFORE: no /32 route"
for r in r-home r-isp1 r-cloud; do echo "$r: $(route32 $r)" | show; done
capture $R eth1 "tcp dst port $MP"
s="$(ms)"; r="$($Q landed "$s" 12 "${HOME_DEVS[@]}" 2>/dev/null)"
cap="$(cap_end)"; srcs="$(grep -oE 'IP 10\.[0-9]+\.[0-9]+\.[0-9]+' <<<"$cap" | sort | uniq -c)"
echo "MQTT packets arriving at the rogue, per source:"; show <<<"${srcs:-(none)}"
if [[ "$(security/wireguard.sh status)" == "wireguard: on" ]]; then
  # Phase 6: the sensors' traffic to ThingsBoard is policy-routed into the WireGuard tunnel
  # (security/wireguard.sh). That rule is checked before any OSPF route, even the rogue's /32.
  say "WireGuard is on: the fake route is in the table, but sensor traffic to ThingsBoard follows the tunnel's own routing rule, which comes first."
  [[ "$(grep -c '10\.1\.' <<<"$srcs")" == 0 ]] && pass "BEFORE (WireGuard on): the rogue gets no Home sensor traffic although its route was accepted" \
    || fail "BEFORE (WireGuard on): rogue sees $(grep -c '10\.1\.' <<<"$srcs") Home sensors"
  [[ "$(grep -c none <<<"$r")" == 0 ]] && pass "BEFORE (WireGuard on): ThingsBoard still gets data from all 6 Home sensors" || fail "BEFORE (WireGuard on): Home data missing: $(xargs <<<"$r")"
else
  [[ "$(grep -c '10\.1\.' <<<"$srcs")" -ge 6 ]] && pass "BEFORE: MQTT traffic of all 6 Home sensors arrives at the rogue" || fail "BEFORE: rogue sees $(grep -c '10\.1\.' <<<"$srcs") Home sensors"
  [[ "$(grep -c none <<<"$r")" == 6 ]] && pass "BEFORE: ThingsBoard gets no new Home data (12 s)" || fail "BEFORE: Home data still arrives: $(xargs <<<"$r")"
fi

say "Step 1: OSPF authentication. Every hello must be signed with a key the rogue does not have."
need ospf-auth=on
t="$(wait_for 60 no_neigh)" && pass "AUTH ON: the rogue is no longer a neighbour (after $t s; OSPF forgets a silent neighbour after 40 s on this interface)" || fail "AUTH ON: still a neighbour"
wait_for 10 no_route >/dev/null && pass "AUTH ON: the fake route is gone" || fail "AUTH ON: fake route still there: $(route32 r-home)"
capture $R eth1 "ip proto 89"; sleep 12; cap="$(cap_end)"
in="$(grep -c 'IP 10.1.30.1 ' <<<"$cap")"; out="$(grep -c 'IP 10.1.30.66 ' <<<"$cap")"
echo "12 s on the rogue's port: $out hello(s) from the rogue, $in from r-home; neighbours: $(neighbor | wc -l)" | show
[[ $out -ge 1 && $in -ge 1 ]] && no_neigh && pass "AUTH ON: both sides send hellos, but r-home refuses the adjacency" || fail "AUTH ON: rogue hellos $out, r-home hellos $in"

say "Step 2: passive interfaces. r-home does not speak OSPF toward sensors at all, so an attacker cannot even see that it is there."
need ospf-passive=on
capture $R eth1 "ip proto 89 and src host 10.1.30.1"; sleep 12; n="$(cap_end | grep -c OSPF)"
echo "hellos from r-home in 12 s: $n" | show
[[ $n == 0 ]] && pass "AUTH + PASSIVE: no OSPF hello reaches the VLAN" || fail "AUTH + PASSIVE: $n hellos seen"

say "The rogue is unplugged. The Home sensors reconnect and send what they kept meanwhile."
rogue_stop
r="$($Q landed "$(ms)" 60 2>/dev/null)"
[[ "$r" != *none* ]] && pass "live data of all 18 sensors is back" || fail "missing: $(grep none <<<"$r" | xargs)"
sleep 3; g="$(max_gap "$DEMO_START" "$(ms)" "${DEVS[@]}")"
awk -v g="$g" 'BEGIN{exit !(g <= 8)}' && pass "no reading lost: largest gap in the stored data $g s" || fail "largest gap in the stored data $g s"
sensors_ok 30
