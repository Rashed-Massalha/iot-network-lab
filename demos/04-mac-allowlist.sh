#!/usr/bin/env bash
# Demo 04, mac-allowlist: a device with another MAC address on the light's switch port.
# Usage: demos/04-mac-allowlist.sh [--quiet]
. "$(dirname "$0")/lib.sh"
title "a different device on the light's switch port"
L=home-lights GOOD=02:00:01:30:00:11 BAD=02:00:01:30:00:99
set_mac() { on_node $L ip link set eth1 address "$1"; }
cleanup_demo() { set_mac $GOOD; }
trydata() { $Q landed "$(ms)" "$1" $L 2>/dev/null; }      # when does a new reading arrive?

say "Someone swaps the light for another device: same port, same IP address, different MAC address. Without an allowlist the switch does not care."
need mac-allowlist=off
set_mac $BAD; echo "home-lights MAC is now $BAD" | show
sleep 1; r="$(trydata 20)"; echo "next reading in ThingsBoard (device, seconds): $r" | show
[[ "$r" != *none* ]] && pass "BEFORE: data from the wrong MAC address is accepted" || fail "BEFORE: no data"

say "With the allowlist, port eth5 accepts frames only from the light's real MAC address."
need mac-allowlist=on
sleep 1; r="$(trydata 15)"; echo "new readings within 15 s (device, seconds): $r" | show
[[ "$r" == *none* ]] && pass "AFTER: the device with the wrong MAC is cut off" || fail "AFTER: data still arrives"
on_node sw-home nft list table bridge iot_mac_allowlist | grep eth5 | show

say "The real MAC address comes back."
set_mac $GOOD
r="$(trydata 40)"; echo "next reading in ThingsBoard (device, seconds): $r" | show
[[ "$r" != *none* ]] && pass "with its real MAC home-lights recovers" || fail "home-lights does not recover"
sensors_ok 30
