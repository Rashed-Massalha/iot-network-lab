#!/bin/sh
# Linux-bridge VLAN switch for the IoT lab (Phase 3).
# Usage (container command): sh /config/vlan-switch.sh /config/ports.conf
#
# Builds one bridge (br0) with VLAN filtering:
#   - access ports: untagged, PVID = the port's VLAN, member of that VLAN only
#   - trunk port:   VLANs listed in TRUNK_VLANS, tagged (802.1Q)
#   - spare ports (SPARE, Phase 5): access ports in the dead VLAN 999, which has no gateway and
#     is not on the trunk. security/dead-vlan.sh off moves them to VLAN 30.
#   - VLAN 1 is on no port (vlan_default_pvid 0)
# The port map comes from the per-switch ports.conf (configs/switches/<switch>.conf).
# containerlab plugs the data links in AFTER the container starts, so the script first
# waits for every listed port to exist. Then it stays alive (sleep).
set -eu
CONF="${1:-/config/ports.conf}"
. "$CONF"
BR=br0
log() { echo "vlan-switch: $*"; }

ports="$TRUNK ${SPARE:-}"
for pv in $ACCESS; do ports="$ports ${pv%%:*}"; done
log "waiting for ports: $ports"
for p in $ports; do
  until ip link show "$p" >/dev/null 2>&1; do sleep 0.5; done
done

ip link show "$BR" >/dev/null 2>&1 || ip link add "$BR" type bridge vlan_filtering 1 vlan_default_pvid 0
ip link set "$BR" up

for pv in $ACCESS; do
  p="${pv%%:*}"; v="${pv##*:}"
  ip link set "$p" master "$BR"
  bridge vlan del dev "$p" vid 1 2>/dev/null || true
  bridge vlan add dev "$p" vid "$v" pvid untagged
  ip link set "$p" up
  log "$p: access port, VLAN $v (untagged)"
done

for p in ${SPARE:-}; do
  ip link set "$p" master "$BR"
  bridge vlan add dev "$p" vid 999 pvid untagged
  ip link set "$p" up
  log "$p: spare port, dead VLAN 999"
done

ip link set "$TRUNK" master "$BR"
bridge vlan del dev "$TRUNK" vid 1 2>/dev/null || true
for v in $TRUNK_VLANS; do bridge vlan add dev "$TRUNK" vid "$v"; done
ip link set "$TRUNK" up
log "$TRUNK: trunk, VLANs $TRUNK_VLANS (tagged)"

bridge vlan show | sed 's/^/vlan-switch: /'
log "ready"
exec sleep infinity
