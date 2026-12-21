#!/usr/bin/env bash
# Demo 01, vlan-acl: the hacked smart light attacks the front door sensor (other VLAN).
# Usage: demos/01-vlan-acl.sh [--quiet]
. "$(dirname "$0")/lib.sh"
title "a hacked light reaches the door sensor"
DOOR=10.1.20.11
listener home-front-door

say "The smart light (VLAN 30) is hacked. Without the ACL, r-home routes between the VLANs, so the light can talk to the door sensor (VLAN 20)."
need vlan-acl=off
ping_from home-lights $DOOR && pass "BEFORE: home-lights pings home-front-door" || fail "BEFORE: ping does not work"
tcp_from home-lights $DOOR 2222 && pass "BEFORE: home-lights opens a TCP connection to home-front-door" || fail "BEFORE: TCP does not work"

say "The light also sends packets with a stolen address from the door's VLAN. Nobody checks the source address."
UP=eth1   # r-home's uplink; with WireGuard on, site traffic to ThingsBoard leaves through the tunnel
docker exec "$(c r-home)" ip link show wg0 >/dev/null 2>&1 && { UP=wg0; echo "(WireGuard is on: watching r-home's tunnel interface wg0)" | show; }
capture r-home $UP "icmp and src host 10.1.20.99"
attack home-lights nping --icmp --source-ip 10.1.20.99 -c 3 --rate 5 $TB_IP >/dev/null 2>&1
n="$(cap_end | grep -c 'echo request')"; echo "spoofed packets leaving r-home: $n of 3" | show
[[ $n == 3 ]] && pass "BEFORE: packets with a faked source address leave the site" || fail "BEFORE: $n of 3 spoofed packets seen"

say "Now the ACL goes on, while the light still has a connection open to the door."
docker rm -f demo-open >/dev/null 2>&1
docker run -d --name demo-open --network "container:$(c home-lights)" $ATTACKER \
  sh -c "(echo one; sleep 6; echo two; sleep 3) | nc $DOOR 2222" >/dev/null
sleep 2; need vlan-acl=on
ping_from home-lights $DOOR && fail "AFTER: ping still works" || pass "AFTER: ping to home-front-door is blocked"
tcp_from home-lights $DOOR 2222 && fail "AFTER: TCP still works" || pass "AFTER: TCP to home-front-door is blocked"
capture r-home $UP "icmp and src host 10.1.20.99"
attack home-lights nping --icmp --source-ip 10.1.20.99 -c 3 --rate 5 $TB_IP >/dev/null 2>&1
n="$(cap_end | grep -c 'echo request')"; echo "spoofed packets leaving r-home: $n of 3" | show
[[ $n == 0 ]] && pass "AFTER: packets with a faked source address are dropped at r-home" || fail "AFTER: $n spoofed packets still leave"
sleep 2; o="$(docker logs demo-open 2>&1 | xargs)"; docker rm -f demo-open >/dev/null 2>&1
echo "answers on the connection opened before the switch: '$o' (sent: one, two)" | show
[[ "$o" == one ]] && pass "AFTER: the already open connection is cut too (connection tracking was flushed)" || fail "AFTER: open connection: '$o'"
sensors_ok
