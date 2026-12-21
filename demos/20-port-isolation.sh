#!/usr/bin/env bash
# Demo 20, port-isolation: two sensors in the same VLAN (home-temperature and home-humidity,
# VLAN 10, sw-home eth1/eth2). The VLAN ACLs on the router never see their traffic: it stays
# inside the switch.
#   BEFORE: a hacked home-temperature pings home-humidity, and ARP-spoofs it ("10.1.10.1, the
#     gateway, is at my MAC"): home-humidity then sends its data to the attacker.
#   AFTER: the switch's access ports are "isolated" (Linux bridge port flag): isolated ports
#     only talk to non-isolated ports (the trunk to the router). Ping and ARP spoof fail; both
#     sensors still reach ThingsBoard through the router.
# Usage: demos/20-port-isolation.sh [--quiet]
. "$(dirname "$0")/lib.sh"
title "two sensors in the same VLAN"
A=home-temperature V=home-humidity
A_MAC=02:00:01:10:00:11 V_MAC=02:00:01:10:00:12 V_IP=10.1.10.12 GW=10.1.10.1
gw_mac() { on_node $V ip neigh show 2>/dev/null | awk -v g="$GW" '$1 == g {for (i = 1; i < NF; i++) if ($i == "lladdr") print $(i+1)}'; }
heal() { on_node $V ip neigh flush to $GW dev eth1 >/dev/null 2>&1; on_node $V ping -c 1 -W 1 $GW >/dev/null 2>&1; }
cleanup_demo() { heal; }
spoof() {  # unsolicited ARP replies to the victim: "GW is at A_MAC", 5 in 2 s (Linux ignores
           # a change within 1 s of the last one: arp locktime)
  attack $A nping --arp --arp-type ARP-reply --arp-sender-mac $A_MAC --arp-sender-ip $GW \
    --arp-target-mac $V_MAC --arp-target-ip $V_IP --dest-mac $V_MAC -e eth1 -c 5 --delay 500ms $V_IP 2>&1 \
    | grep -E "^Raw packets sent" | show
  local m; m="$(gw_mac)"; echo "$V thinks the gateway $GW is at: ${m:-?}" | show
  [[ "$m" == "$A_MAC" ]]
}
REAL="$(gw_mac)"; [[ -n "$REAL" ]] || { heal; REAL="$(gw_mac)"; }

say "Without isolation the switch forwards between its own ports: the router (and its ACLs) never sees this traffic."
need port-isolation=off
ping_from $A $V_IP && pass "BEFORE: $A pings $V directly" || fail "BEFORE: ping $A -> $V fails"
if spoof; then pass "BEFORE: ARP spoof works: $V now sends its traffic to $A (man in the middle)"; else fail "BEFORE: ARP spoof did not take"; fi
heal; echo "$V's gateway entry restored: $(gw_mac)" | show

say "Port isolation: every access port of the three switches is isolated; only the trunk is not."
need port-isolation=on
on_node sw-home bridge -d link show 2>/dev/null | awk '/^[0-9]+:/ {p=$2} /isolated on/ {print p, "isolated"}' | xargs | show
ping_from $A $V_IP && fail "AFTER: $A still pings $V" || pass "AFTER: $A cannot ping $V any more"
if spoof; then fail "AFTER: ARP spoof still works"; else pass "AFTER: ARP spoof fails: $V keeps the real gateway (${REAL:-?})"; fi
heal
ping_from $A $GW && pass "AFTER: $A still reaches its gateway (through the trunk)" || fail "AFTER: $A cannot reach its gateway"
ping_from $V $GW && pass "AFTER: $V still reaches its gateway" || fail "AFTER: $V cannot reach its gateway"
sensors_ok 30
