#!/usr/bin/env bash
# Demo 03, dead-vlan: someone plugs a laptop into the free switch port at Home.
# Usage: demos/03-dead-vlan.sh [--quiet]
. "$(dirname "$0")/lib.sh"
MP="$(mqtt_port)"      # MQTT port the sensors use: 1883, or 8883 while mqtt-tls is on (Phase 6)
title "a stranger plugs into the spare switch port"
R=rogue-home
cleanup_demo() { on_node $R ip addr flush dev eth1; }
on_node $R sh -c "ip addr flush dev eth1; ip addr add 10.1.30.66/24 dev eth1; ip link set eth1 up; ip route replace default via 10.1.30.1"
probe() {  # prints three words: gateway sensor thingsboard = yes|no
  local o=""; on_node $R ip neigh flush dev eth1
  on_node $R ping -c 2 -W 1 10.1.30.1  >/dev/null 2>&1 && o+="yes " || o+="no "
  on_node $R ping -c 2 -W 1 10.1.30.12 >/dev/null 2>&1 && o+="yes " || o+="no "
  on_node $R nc -z -w 2 $TB_IP $MP    >/dev/null 2>&1 && o+="yes"  || o+="no"
  echo "$o"; }

say "The attacker plugs a device into the free port eth8 of the Home switch and takes an address from VLAN 30."
# port-isolation (Phase 7) also stops the rogue from reaching the power meter; it is switched
# off here so the demo shows what dead-vlan alone does (state.conf is restored at the end)
need dead-vlan=off port-isolation=off
sleep 1; p="$(probe)"; echo "reaches gateway / power meter / ThingsBoard:$MP: $p" | show
[[ "$p" == "yes yes yes" ]] && pass "BEFORE: the rogue device reaches the gateway, a sensor and ThingsBoard" || fail "BEFORE: $p"

say "Now spare ports are in VLAN 999: no gateway, not on the trunk, nobody else in it."
need dead-vlan=on
p="$(probe)"; echo "reaches gateway / power meter / ThingsBoard:$MP: $p" | show
[[ "$p" == "no no no" ]] && pass "AFTER: the rogue device reaches nothing, not even the gateway" || fail "AFTER: $p"
sensors_ok
