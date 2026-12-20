#!/bin/sh
# Sensor network set-up (Phase 3). Container command: sh /config/sensor-init.sh
# Environment (set per node in lab/iot.clab.yml):
#   SENSOR_IP  address/prefix on eth1, e.g. 10.1.10.11/24
#   SENSOR_GW  default gateway (the site router's VLAN sub-interface), e.g. 10.1.10.1
# The sensor has no management interface: eth1 is its only network. containerlab plugs
# eth1 in after the container starts, so wait for it first. The MAC address of eth1 is
# fixed in the topology file. Phase 4 adds the telemetry loop; for now it idles.
set -eu
: "${SENSOR_IP:?SENSOR_IP not set}" "${SENSOR_GW:?SENSOR_GW not set}"
until ip link show eth1 >/dev/null 2>&1; do sleep 0.5; done
ip link set eth1 up
ip -4 addr show dev eth1 | grep -q "inet ${SENSOR_IP%/*}/" || ip addr add "$SENSOR_IP" dev eth1
until ip route replace default via "$SENSOR_GW" dev eth1 2>/dev/null; do sleep 0.5; done
echo "sensor: eth1 $SENSOR_IP, default via $SENSOR_GW"
exec sleep infinity
