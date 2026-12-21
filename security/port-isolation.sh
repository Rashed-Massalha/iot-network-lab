#!/usr/bin/env bash
# port-isolation (Phase 7, switches): every access port of the bridge is "isolated". The Linux
# bridge forwards nothing from one isolated port to another isolated port, so sensors in the
# same VLAN can no longer reach (or ARP-spoof) each other. The trunk to the site router is not
# isolated, so every sensor still reaches its gateway and, through it, ThingsBoard.
#   on:  bridge link set dev <port> isolated on   for every bridge port except the trunk
#   off: isolated off
# Closes the Phase 5 open issue "sensors in the same VLAN can reach each other".
# Usage: security/port-isolation.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
MEASURE=port-isolation
case "${1:-}" in on|off|status) ;; *) echo "usage: security/$MEASURE.sh on|off|status" >&2; exit 2;; esac

trunk_of() { awk -F'"' '/^TRUNK=/ {print $2}' "configs/switches/$1.conf"; }
# access ports = all bridge ports except the trunk (sensor ports and spare ports)
ports_of() { local t; t="$(trunk_of "$1")"; sh_node "$1" "ls /sys/class/net/br0/brif" | grep -vx "$t"; }
# isolated flags of the access ports, one per line ("1" or "0")
flags_of() { local p; for p in $(ports_of "$1"); do sh_node "$1" "cat /sys/class/net/$p/brport/isolated"; done; }
is_on()  { local f; f="$(flags_of "$1")"; [[ -n "$f" ]] && ! grep -qx 0 <<<"$f"; }
any_on() { grep -qx 1 <<<"$(flags_of "$1")"; }     # for "off": one isolated port is enough
_set()   { local p; for p in $(ports_of "$1"); do on_node "$1" bridge link set dev "$p" isolated "$2" || return 1; done; }
turn_on()  { _set "$1" on; }
turn_off() { _set "$1" off; }

need_lab $SWITCHES
if [[ $1 == off ]]; then run_toggle off any_on turn_on turn_off $SWITCHES
else run_toggle "$1" is_on turn_on turn_off $SWITCHES; fi
