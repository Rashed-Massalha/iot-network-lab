#!/usr/bin/env bash
# Demo 11, mqtt-tls: an eavesdropper on the ISP link between Home and r-isp1 (r-isp1 eth1).
#   BEFORE (plain MQTT): readings AND access tokens are readable in the capture. The demo takes
#     home-front-door's token out of the capture and uses it from home-lights' network to send
#     a fake "front door open" as home-front-door; ThingsBoard stores it.
#   AFTER (MQTT over TLS): only encrypted TLS records, no token in the capture.
#   Then the stolen token is replaced (rotated) and home-front-door recovers.
# Captures: demos/captures/11-before.pcap, 11-after.pcap (git-ignored, mode 600: the "before"
# capture contains every Home token). Needs x509 and wireguard off (the demo switches them).
# Usage: demos/11-tls.sh [--quiet]
. "$(dirname "$0")/lib.sh"
title "eavesdropping on the ISP link: MQTT without and with TLS"
V=home-front-door VIP=10.1.20.11
CAPS=demos/captures STOLEN=demos/captures/11-stolen.token
P="python3 tests/pcap_mqtt.py"
cleanup_demo() { rm -f "$STOLEN"; }
sniff() {  # FILE: 16 s on r-isp1 eth1; home-front-door reconnects once meanwhile (a new login)
  pcap_start r-isp1 eth1 "host $TB_IP" "$1"; reconnect_sensor $V; sleep 14; pcap_stop
}

say "The attacker taps the ISP link between Home and r-isp1. Without TLS, MQTT is plain text: watch home-front-door log in."
need x509=off wireguard=off mqtt-tls=off
sniff $CAPS/11-before.pcap
o="$($P $CAPS/11-before.pcap --tokens-out "$STOLEN" --client $V)"
grep -E "^(packets|mqtt-connect client=$V|mqtt-publish from $VIP|token)" <<<"$o" | head -6 | show
grep -q "^mqtt-connect client=$V user=...." <<<"$o" && [[ -s $STOLEN ]] \
  && pass "BEFORE: $V's login and access token are readable in the capture (shown masked here)" || fail "BEFORE: no token of $V in the capture"
grep -q "^mqtt-publish from 10\.1\." <<<"$o" && pass "BEFORE: the readings are readable too ($(grep -c '^mqtt-publish from' <<<"$o") messages shown)" || fail "BEFORE: no readable reading"

say "With the stolen token, the hacked light (home-lights) pretends to be the front door and reports it open."
T=$(( $(ms) / 1000 * 1000 + 777 ))          # a timestamp no real reading has (they end in 000)
o="$(mqtt_try home-lights 1883 token:"$STOLEN" "attacker-$$" v1/devices/me/telemetry "{\"ts\":$T,\"values\":{\"open\":1}}")"; rc=$?
sleep 2
v="$(tb_api GET "/api/plugins/telemetry/DEVICE/$(tb_device_id $V)/values/timeseries?keys=open&startTs=$T&endTs=$((T + 1))" | jq -r '.open[0].value // "none"')"
echo "publish from home-lights (10.1.30.11) as $V: exit $rc ${o:+($o)}; ThingsBoard, $V open at $(date -u -d @$((T / 1000)) +%T).777: $v" | show
[[ $rc == 0 && $v == 1 ]] && pass "BEFORE: ThingsBoard stored the fake 'door open' as $V" || fail "BEFORE: fake reading not stored (rc $rc, value $v)"

say "Now MQTT over TLS: the same capture on the same link."
need mqtt-tls=on
sniff $CAPS/11-after.pcap
o="$($P $CAPS/11-after.pcap --tokens-out "$CAPS/11-after.token" --client $V --search sensors/tokens/$V.token)"
grep -E "^(packets|tls from $VIP|mqtt-|search)" <<<"$o" | head -6 | show
rm -f "$CAPS/11-after.token"
! grep -q '^mqtt-' <<<"$o" && grep -q "^tls from $VIP > $TB_IP:8883 handshake=[1-9]" <<<"$o" \
  && pass "AFTER: only TLS records (handshake, then encrypted application data); no MQTT readable" || fail "AFTER: capture not as expected"
grep -q "search .*: not found" <<<"$o" && pass "AFTER: $V's token appears nowhere in the capture" || fail "AFTER: token found in the capture"

say "The stolen token stays valid until it is replaced. Rotate it: new token in ThingsBoard and in the sensor's token file."
rotate_token $V && pass "token of $V rotated (ThingsBoard + sensors/tokens/$V.token)" || fail "rotation failed"
o="$(mqtt_try home-lights 8883 token:"$STOLEN" "attacker-$$")"; rc=$?
echo "attacker with the old token over TLS: exit $rc ($o)" | show
[[ $rc != 0 ]] && pass "the stolen token is refused now" || fail "the stolen token still works"
r="$($Q landed "$(ms)" 30 $V 2>/dev/null)"; echo "$r" | show
[[ "$r" != *none* ]] && pass "$V reconnected with its new token and delivers again" || fail "$V does not deliver after the rotation"
echo "captures for Wireshark: $CAPS/11-before.pcap, $CAPS/11-after.pcap (contain tokens: never commit or share)" | show
sensors_ok
