#!/usr/bin/env bash
# Demo 06, ospf-passive: what a sensor can overhear about the routing.
# Usage: demos/06-passive-hellos.sh [--quiet]
. "$(dirname "$0")/lib.sh"
title "routing messages on the sensor network"
S="home-lights factory-vibration farm-humidity"
listen() { attack "$1" timeout 13 tcpdump -i eth1 -nn -l "ip proto 89" 2>/dev/null; }
count_all() { local s d; d="$(mktemp -d)"; for s in $S; do listen "$s" > "$d/$s" & done; wait
  for s in $S; do echo "$s $(grep -c OSPF "$d/$s") $(grep -m1 OSPF "$d/$s" | cut -c1-90)"; done; rm -rf "$d"; }

say "A sensor only has to listen. Without passive interfaces the site routers send an OSPF hello into every VLAN every 10 s."
need ospf-passive=off; sleep 1
o="$(count_all)"; show <<<"$o"
[[ "$(awk '$2 >= 1' <<<"$o" | wc -l)" == 3 ]] && pass "BEFORE: hellos are visible on a sensor at all 3 sites" || fail "BEFORE: hellos missing"

say "Passive: the subnets stay in OSPF, but the router is silent toward the sensors."
need ospf-passive=on; sleep 1
o="$(count_all)"; show <<<"$o"
[[ "$(awk '$2 == 0' <<<"$o" | wc -l)" == 3 ]] && pass "AFTER: no hello in 13 s on any of them" || fail "AFTER: hellos still visible"
sensors_ok
