#!/usr/bin/env bash
# dead-vlan (switches): spare ports (eth8 and up) sit in VLAN 999, which has no gateway and
# is not on the trunk. Off = the spare port is in VLAN 30 like a normal sensor port.
# Today only sw-home has a spare port (eth8, rogue-home); a port added later is covered too.
# Usage: security/dead-vlan.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
MEASURE=dead-vlan
DEAD=999 LIVE=30
case "${1:-}" in on|off|status) ;; *) echo "usage: security/dead-vlan.sh on|off|status" >&2; exit 2;; esac
need_lab $SWITCHES
spares() { on_node "$1" ls /sys/class/net | grep -E "^eth([89]|[1-9][0-9]+)$"; }
set_vlan() {  # SWITCH VLAN: the spare ports become access ports of that VLAN only
  local p
  for p in $(spares "$1"); do
    sh_node "$1" "ip link set $p master br0 up
      for v in \$(bridge -j vlan show dev $p | grep -o \"\\\"vlan\\\":[0-9]*\" | cut -d: -f2); do bridge vlan del dev $p vid \$v; done
      bridge vlan add dev $p vid $2 pvid untagged; bridge fdb flush dev $p 2>/dev/null || true" || return 1
  done
}
is_on()   { local p; for p in $(spares "$1"); do
              [[ "$(on_node "$1" bridge -j vlan show dev "$p" | grep -o "\"vlan\":[0-9]*" | cut -d: -f2 | xargs)" == "$DEAD" ]] || return 1; done; }
turn_on()  { set_vlan "$1" $DEAD; }
turn_off() { set_vlan "$1" $LIVE; }
WITH_SPARES=""; for s in $SWITCHES; do [[ -n "$(spares "$s")" ]] && WITH_SPARES+="$s "; done
[[ -n "$WITH_SPARES" ]] || { echo "dead-vlan: on (no switch has a spare port)"; exit 0; }
run_toggle "$1" is_on turn_on turn_off $WITH_SPARES
