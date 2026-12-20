#!/usr/bin/env bash
# Demo 12, wireguard: what the ISP still sees when MQTT is already encrypted with TLS.
#   BEFORE: sensor addresses, port 8883 and who talks to whom are visible on r-isp1 (content
#     encrypted, metadata visible); traceroute from a sensor shows the ISP routers.
#   AFTER: only UDP 51820 between router loopbacks; no sensor address; traceroute shows the
#     sensor's gateway, the tunnel end at r-cloud (10.254.0.1) and ThingsBoard, no ISP hop.
# Captures: demos/captures/12-before.pcap, 12-after.pcap (git-ignored).
# Usage: demos/12-wireguard.sh [--quiet]
. "$(dirname "$0")/lib.sh"
title "what the ISP sees: TLS alone, then TLS inside WireGuard"
CAPS=demos/captures P="python3 tests/pcap_mqtt.py"
ISP_ADDRS="$(for r in r-isp1 r-isp2; do on_node $r ip -4 -o addr show | awk '{split($4,a,"/"); print a[1]}'; done | grep -v '^127\.' | xargs)"
sniff() { pcap_start r-isp1 any "not ip proto 89" "$1"; sleep 12; pcap_stop; $P "$1"; }
trace() { attack home-lights traceroute -I -n -q 1 -w 1 -m 8 $TB_IP 2>/dev/null | awk 'NR > 1 {print $2}' | xargs; }
isp_hops() { local h n=0; for h in $1; do [[ " $ISP_ADDRS " == *" $h "* ]] && n=$((n + 1)); done; echo $n; }

say "MQTT is encrypted (TLS), but an ISP still sees every packet's addresses and ports: which sensor talks to which server, how often."
need mqtt-tls=on wireguard=off
o="$(sniff $CAPS/12-before.pcap)"; grep -E '^(packets|flow|sensor-addresses)' <<<"$o" | head -8 | show
n="$(grep -oE '^sensor-addresses [0-9]+' <<<"$o" | cut -d' ' -f2)"
[[ "${n:-0}" -ge 6 ]] && grep -q "tcp/8883" <<<"$o" && pass "BEFORE: $n sensor addresses and their MQTT/TLS connections (8883) to $TB_IP are visible on r-isp1" \
  || fail "BEFORE: sensor addresses visible: ${n:-0}"
h="$(trace)"; echo "traceroute home-lights -> $TB_IP: $h" | show
[[ "$(isp_hops "$h")" -ge 1 ]] && pass "BEFORE: traceroute shows $(isp_hops "$h") ISP router hop(s)" || fail "BEFORE: no ISP hop in '$h'"

say "WireGuard: the site router wraps everything for ThingsBoard into one encrypted UDP stream to r-cloud."
need wireguard=on; sleep 3
o="$(sniff $CAPS/12-after.pcap)"; grep -E '^(packets|flow|sensor-addresses)' <<<"$o" | head -8 | show
n="$(grep -oE '^sensor-addresses [0-9]+' <<<"$o" | cut -d' ' -f2)"
others="$(grep '^flow' <<<"$o" | grep -vE '^flow 10\.255\.0\.[0-9]+ > 10\.255\.0\.[0-9]+ udp/51820 ' | head -3)"
[[ "${n:-1}" == 0 ]] && grep -qE '^flow 10\.255\.0\.[0-9]+ > 10\.255\.0\.21 udp/51820' <<<"$o" && [[ -z "$others" ]] \
  && pass "AFTER: only UDP 51820 between router loopbacks; no sensor address visible" || fail "AFTER: sensor addresses ${n:-?}; other flows: $(xargs <<<"$others")"
h="$(trace)"; echo "traceroute home-lights -> $TB_IP: $h" | show
[[ "$(isp_hops "$h")" == 0 && " $h " == *" 10.254.0.1 "* ]] && pass "AFTER: traceroute: gateway, tunnel end at r-cloud (10.254.0.1), ThingsBoard; the ISP hops are hidden in the tunnel" \
  || fail "AFTER: traceroute '$h'"
on_node r-cloud wg show wg0 latest-handshakes | while read -r k t; do
  for r in r-home r-factory r-farm; do [[ "$(cat secrets/wireguard/$r.pub)" == "$k" ]] && echo "r-cloud <-> $r: last handshake $(( $(date +%s) - t )) s ago"; done
done | show
sensors_ok
