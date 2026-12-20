#!/usr/bin/env bash
# Demo 09, rate-limit: connection flood from the hacked light (500 SYN/s for 10 s).
# Usage: demos/09-flood.sh [--quiet]
. "$(dirname "$0")/lib.sh"
MP="$(mqtt_port)"      # MQTT port the sensors use: 1883, or 8883 while mqtt-tls is on (Phase 6)
title "the hacked light floods ThingsBoard"
RATE=500 COUNT=5000
OTHERS=(); for d in "${DEVS[@]}"; do [[ $d != home-lights ]] && OTHERS+=("$d"); done
probe() {  # temporary counter for SYNs from home-lights that leave r-cloud toward ThingsBoard
  docker exec -i "$(c r-cloud)" nft -f - <<N
table inet demo_count
delete table inet demo_count
table inet demo_count {
  chain out {
    type filter hook postrouting priority 0; policy accept;
    oifname "eth3" ip saddr 10.1.30.11 tcp dport $MP tcp flags & (syn | ack) == syn counter
  }
  chain in {
    type filter hook prerouting priority -400; policy accept;
    iifname { "eth1", "eth2", "wg0" } ip saddr 10.1.30.11 tcp dport $MP tcp flags & (syn | ack) == syn counter
  }
}
N
}
count() { on_node r-cloud nft list chain inet demo_count "$1" | grep -oE 'packets [0-9]+' | cut -d' ' -f2; }
cleanup_demo() { on_node r-cloud nft delete table inet demo_count 2>/dev/null; }
flood() { attack home-lights nping --tcp --flags syn -p $MP --rate $RATE -c $COUNT -H -N $TB_IP 2>&1 | grep -E 'Raw packets sent|completed' | show; }
run() {
  probe; local s; s="$(ms)"; flood; sleep 6
  IN="$(count in)"; OUT="$(count out)"; GAP="$(max_gap $((s - 6000)) "$(ms)" "${OTHERS[@]}")"
  echo "SYNs arriving at r-cloud: $IN;  passed on to ThingsBoard (eth3): $OUT;  largest gap of the other 17 sensors: $GAP s" | show; }
gap_ok() { awk -v g="$GAP" 'BEGIN{exit !(g <= 8)}'; }

say "The light opens connections as fast as it can: $RATE per second for $((COUNT / RATE)) s. Without a limit, all of them hit ThingsBoard."
need rate-limit=off; run
[[ $OUT -ge $((COUNT * 9 / 10)) ]] && pass "BEFORE: the flood reaches ThingsBoard ($OUT of $COUNT SYNs)" || fail "BEFORE: only $OUT of $COUNT SYNs arrive"
gap_ok && pass "BEFORE: the other 17 sensors have no data gap ($GAP s; this flood is small on purpose)" || fail "BEFORE: gap $GAP s"

say "r-cloud now allows each sensor 2 new connections per second (5 in a burst). A real sensor needs one every few minutes at most."
need rate-limit=on; run
[[ $OUT -le 60 && $IN -ge $((COUNT * 9 / 10)) ]] && pass "AFTER: r-cloud drops the flood: only $OUT of $IN SYNs reach ThingsBoard" || fail "AFTER: $OUT of $IN SYNs pass"
on_node r-cloud nft list chain inet iot_rate_limit drop_syn | grep counter | show
gap_ok && pass "AFTER: the other 17 sensors have no data gap ($GAP s)" || fail "AFTER: gap $GAP s"
sensors_ok
