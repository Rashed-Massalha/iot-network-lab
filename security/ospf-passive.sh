#!/usr/bin/env bash
# ospf-passive (r-home, r-factory, r-farm): the VLAN interfaces are passive, so no OSPF hello
# goes to the sensors and no neighbour is accepted there. The VLAN subnets stay announced.
# r-cloud eth3 is passive in both states (frr.conf). Runtime only (vtysh, never saved).
# Usage: security/ospf-passive.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
MEASURE=ospf-passive
case "${1:-}" in on|off|status) ;; *) echo "usage: security/ospf-passive.sh on|off|status" >&2; exit 2;; esac
need_lab $SITE_ROUTERS
apply() {  # ROUTER [no]
  local i; { echo "configure terminal"; for i in $(vlan_ifs "$1"); do printf "interface %s\n%s ip ospf passive\nexit\n" "$i" "${2:-}"; done; } \
    | docker exec -i "$(c "$1")" vtysh >/dev/null; }
is_on() { local i; for i in $(vlan_ifs "$1"); do
            on_node "$1" vtysh -c "show ip ospf interface $i" | grep -c "No Hellos (Passive interface)" >/dev/null || return 1; done; }
turn_on()  { apply "$1"    && is_on "$1"; }
turn_off() { apply "$1" no && ! is_on "$1"; }
run_toggle "$1" is_on turn_on turn_off $SITE_ROUTERS
