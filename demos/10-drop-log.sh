#!/usr/bin/env bash
# Demo 10, drop-logging: the attacks leave traces, and a flood cannot fill the disk.
# Usage: demos/10-drop-log.sh [--quiet]
. "$(dirname "$0")/lib.sh"
MP="$(mqtt_port)"      # MQTT port the sensors use: 1883, or 8883 while mqtt-tls is on (Phase 6)
title "who tried what?"
LOG=/var/log/iot-drops.log
lines() { sh_node "$1" "cat $LOG.1 $LOG 2>/dev/null" | wc -l; }
new_lines() { sh_node "$1" "cat $LOG.1 $LOG 2>/dev/null" | tail -n +$(($2 + 1)); }
attacks() { attack home-lights sh -c "ping -c 2 -W 1 10.1.20.11; ping -c 2 -W 1 10.2.10.11" >/dev/null 2>&1; sleep 2; }
need vlan-acl=on site-isolation=on rate-limit=on

say "The light tries the attacks of demo 01 and 02 again. They fail, but without logging nobody notices."
need drop-logging=off
b="$(lines r-home)"; attacks; n="$(new_lines r-home "$b" | wc -l)"
[[ $n == 0 ]] && pass "BEFORE: the blocked attacks leave no trace" || fail "BEFORE: $n new lines"

say "With logging, r-home writes down the rule, the source and the target."
need drop-logging=on
b="$(lines r-home)"; attacks; o="$(new_lines r-home "$b" | grep 'SRC=10.1.30.11')"
grep -oE '^[A-Z].*' <<<"$o" | sed -E 's/ (LEN|TOS|PREC|TTL|ID|MARK)=[^ ]*//g' | head -6 | show
grep 'r-home vlan-acl/vlan:' <<<"$o" | grep -q 'DST=10.1.20.11' && pass "AFTER: demo 01's attack is in the log (r-home vlan-acl/vlan)" || fail "AFTER: no vlan-acl line"
grep 'r-home site-isolation/site:' <<<"$o" | grep -q 'DST=10.2.10.11' && pass "AFTER: demo 02's attack is in the log (r-home site-isolation/site)" || fail "AFTER: no site-isolation line"

say "Now the flood of demo 09: thousands of dropped packets, but at most 10 log lines per second."
b="$(lines r-cloud)"
c0="$(on_node r-cloud nft list chain inet iot_rate_limit drop_syn | grep -oE 'packets [0-9]+' | cut -d' ' -f2)"
t0="$(date +%s%3N)"
attack home-lights nping --tcp --flags syn -p $MP --rate 500 -c 5000 -H -N $TB_IP >/dev/null 2>&1; sleep 2
secs=$(( ($(date +%s%3N) - t0 + 999) / 1000 ))
max=$(( 20 + 10 * secs + 5 ))   # log limit: 10 lines/s, burst 20 (+5 for a second boundary)
c1="$(on_node r-cloud nft list chain inet iot_rate_limit drop_syn | grep -oE 'packets [0-9]+' | cut -d' ' -f2)"
n="$(new_lines r-cloud "$b" | grep -c 'rate-limit/syn')"
echo "dropped: $((c1 - c0)) packets in $secs s (flood + 2 s);  logged: $n lines (allowed: at most $max)" | show
new_lines r-cloud "$b" | grep 'rate-limit/syn' | head -1 | cut -c1-170 | show
[[ $((c1 - c0)) -ge 4000 && $n -ge 20 && $n -le $max ]] && pass "the log limit holds: $n lines for $((c1 - c0)) dropped packets" || fail "$n lines for $((c1 - c0)) drops"
sensors_ok
