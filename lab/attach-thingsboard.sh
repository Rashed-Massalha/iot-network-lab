#!/usr/bin/env bash
# Attaches the ThingsBoard container to the lab (cloud subnet 10.100.0.0/24 behind r-cloud).
# Idempotent: safe to run any number of times; it only adds what is missing.
#
#   1. veth link   r-cloud eth3  <->  thingsboard eth1   (created if missing)
#   2. inside ThingsBoard: eth1 up, 10.100.0.10/24, route 10.0.0.0/8 via 10.100.0.1
#      (the default route is NOT touched: it stays on Docker's network for PostgreSQL
#      and for host access to 8080 / 127.0.0.1:1883)
#   3. r-cloud eth3 up with 10.100.0.1/24 (normally re-applied by FRR on its own)
#   4. check: r-cloud pings 10.100.0.10
#
# Why a helper container: the tb-node image has no `ip` tool and runs as a non-root user.
# A short-lived netshoot container joins ThingsBoard's network namespace with NET_ADMIN,
# runs the ip commands and exits, so ThingsBoard itself needs no extra privileges.
#
# When to run: after `containerlab deploy -t lab/iot.clab.yml`, and after every restart or
# recreate of the ThingsBoard container (a restart gives it a new network namespace, which
# deletes the lab link).
#
# Usage: lab/attach-thingsboard.sh
set -euo pipefail

TB=thingsboard
RC=clab-iot-r-cloud
TB_IF=eth1
RC_IF=eth3
TB_ADDR=10.100.0.10/24
RC_ADDR=10.100.0.1/24
GW=10.100.0.1
LAB_NET=10.0.0.0/8
NETSHOOT=nicolaka/netshoot:v0.17

running() { [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == true ]]; }
in_tb() {  # run a shell snippet inside ThingsBoard's network namespace with NET_ADMIN
  docker run --rm --network "container:$TB" --cap-add NET_ADMIN "$NETSHOOT" sh -c "$1"
}

running "$TB" || { echo "ERROR: container '$TB' is not running (start ThingsBoard first: cd thingsboard && docker compose up -d)" >&2; exit 1; }
running "$RC" || { echo "ERROR: container '$RC' is not running (deploy the lab first: containerlab deploy -t lab/iot.clab.yml)" >&2; exit 1; }

# --- 1. veth link -------------------------------------------------------------
tb_has_if=no; rc_has_if=no
in_tb "ip link show $TB_IF" >/dev/null 2>&1 && tb_has_if=yes
docker exec "$RC" ip link show "$RC_IF" >/dev/null 2>&1 && rc_has_if=yes

if [[ $tb_has_if == yes && $rc_has_if == yes ]]; then
  echo "link:   $RC:$RC_IF <-> $TB:$TB_IF already present"
else
  # A leftover end on one side (its peer is gone) would block re-creation: remove it.
  [[ $rc_has_if == yes ]] && { echo "link:   removing stale $RC:$RC_IF"; docker exec "$RC" ip link del "$RC_IF"; }
  [[ $tb_has_if == yes ]] && { echo "link:   removing stale $TB:$TB_IF"; in_tb "ip link del $TB_IF"; }
  # containerlab logs to stderr; keep it quiet unless the command fails.
  if ! out="$(containerlab tools veth create -a "$RC:$RC_IF" -b "$TB:$TB_IF" 2>&1)"; then
    echo "$out" >&2
    echo "ERROR: could not create the veth link" >&2
    exit 1
  fi
  echo "link:   created $RC:$RC_IF <-> $TB:$TB_IF"
fi

# --- 2. ThingsBoard side: address and route ------------------------------------
in_tb "
  set -e
  ip link set $TB_IF up
  if ip -4 addr show dev $TB_IF | grep -q 'inet $TB_ADDR '; then
    echo 'tb:     $TB_ADDR on $TB_IF already present'
  else
    ip addr add $TB_ADDR dev $TB_IF && echo 'tb:     added $TB_ADDR on $TB_IF'
  fi
  if ip route show $LAB_NET | grep -q 'via $GW dev $TB_IF'; then
    echo 'tb:     route $LAB_NET via $GW already present'
  else
    ip route replace $LAB_NET via $GW dev $TB_IF && echo 'tb:     route $LAB_NET via $GW set'
  fi
"

# --- 3. r-cloud side -----------------------------------------------------------
docker exec "$RC" ip link set "$RC_IF" up
if docker exec "$RC" ip -4 addr show dev "$RC_IF" | grep -q "inet $RC_ADDR "; then
  echo "rcloud: $RC_ADDR on $RC_IF present"
else
  # FRR normally re-applies the address from frr.conf when the interface reappears;
  # if not, apply the same config line through vtysh.
  docker exec "$RC" vtysh -c "configure terminal" -c "interface $RC_IF" -c "ip address $RC_ADDR" >/dev/null
  echo "rcloud: applied $RC_ADDR on $RC_IF via vtysh"
fi

# --- 4. check ------------------------------------------------------------------
for i in $(seq 1 10); do
  if docker exec "$RC" ping -c 1 -W 1 "${TB_ADDR%/*}" >/dev/null 2>&1; then
    echo "check:  r-cloud reaches ThingsBoard at ${TB_ADDR%/*}  -> OK"
    exit 0
  fi
  sleep 1
done
echo "check:  r-cloud cannot reach ${TB_ADDR%/*}  -> FAILED" >&2
exit 1
