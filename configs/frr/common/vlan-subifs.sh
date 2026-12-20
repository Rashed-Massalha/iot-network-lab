#!/bin/sh
# Creates 802.1Q sub-interfaces on a site router's trunk port (Phase 3, router-on-a-stick).
# Usage (containerlab exec, after links exist): sh /config/vlan-subifs.sh <trunk> <vlan>...
#   e.g. sh /config/vlan-subifs.sh eth2 10 20 30   ->  eth2.10, eth2.20, eth2.30
# FRR (zebra) cannot create VLAN interfaces, so this script creates them; the gateway
# addresses and OSPF settings for eth2.10 etc. are in the router's frr.conf, and zebra
# applies them as soon as the interfaces appear. Safe to run again.
set -eu
TRUNK="$1"; shift
ip link set "$TRUNK" up
for v in "$@"; do
  ip link show "$TRUNK.$v" >/dev/null 2>&1 || ip link add link "$TRUNK" name "$TRUNK.$v" type vlan id "$v"
  ip link set "$TRUNK.$v" up
  echo "vlan-subifs: $TRUNK.$v up"
done
