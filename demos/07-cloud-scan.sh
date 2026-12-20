#!/usr/bin/env bash
# Demo 07, cloud-firewall: port scan of ThingsBoard from the hacked light.
# Usage: demos/07-cloud-scan.sh [--quiet]
. "$(dirname "$0")/lib.sh"
MP="$(mqtt_port)"      # MQTT port the sensors use: 1883, or 8883 while mqtt-tls is on (Phase 6)
title "port scan of ThingsBoard"
PORTS="1-100,443,1099,1883,2181,5005,5432,5683-5688,7070,8080,8081,8443,8883,9001,9010,9090,9092"
scan() { attack home-lights nmap -n -Pn -sS --max-rate 80 --max-retries 1 --host-timeout 40s -p "$PORTS" $TB_IP; }
summary_of() { awk '/^[0-9]+\/tcp/ || /Not shown/' <<<"$1" | show; }
open_of() { awk '/^[0-9]+\/tcp +open /{split($1,a,"/"); print a[1]}' <<<"$1" | xargs; }

say "The hacked light scans ThingsBoard to find something to attack."
need cloud-firewall=off
o="$(scan)"; summary_of "$o"; ports="$(open_of "$o")"
[[ " $ports " == *" $MP "* && " $ports " == *" 8080 "* ]] && pass "BEFORE: the scan finds open ports: $ports" || fail "BEFORE: open ports '$ports'"

say "Default deny on r-cloud: only MQTT (1883, 8883) may pass. Everything else does not even get an answer."
need cloud-firewall=on
o="$(scan)"; summary_of "$o"; ports="$(open_of "$o")"
[[ -n "$ports" && -z "$(tr ' ' '\n' <<<"$ports" | grep -vE '^(1883|8883)$')" ]] \
  && pass "AFTER: open ports: $ports (the MQTT ports; with mqtt-tls on, 1883 is also dropped)" || fail "AFTER: open ports '$ports'"
n="$(grep -oE 'Not shown: [0-9]+ filtered' <<<"$o" | grep -oE '[0-9]+')"
[[ "${n:-0}" -ge 100 ]] && pass "AFTER: $n ports are filtered (no answer at all)" || fail "AFTER: only '${n:-0}' ports filtered"
sensors_ok
