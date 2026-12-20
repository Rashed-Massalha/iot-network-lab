#!/usr/bin/env bash
# mqtt-tls (Phase 6): the sensors send MQTT over TLS (port 8883) and check ThingsBoard's
# certificate against the lab CA; r-cloud drops plain MQTT (1883) from the site subnets.
#   on:  mode file -> tls, every sensor reconnects once (its own random 2-5 s delay), then
#        r-cloud gets the table iot_mqtt_tls (configs/security/mqtt-tls.nft)
#   off: x509 is switched off first if it is on (it needs TLS); the table goes, mode -> plain,
#        every sensor reconnects once
# The sensors keep their access tokens (now sent inside TLS). ThingsBoard's plain listener
# (1883) stays on, because the "off" state uses it.
# Usage: security/mqtt-tls.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
MEASURE=mqtt-tls FAMILY=inet TABLE=iot_mqtt_tls
case "${1:-}" in on|off|status) ;; *) echo "usage: security/mqtt-tls.sh on|off|status" >&2; exit 2;; esac
need_lab r-cloud
fw_on()   { nft_is_on r-cloud; }
mode_on() { [[ "$(mode_now)" == tls || "$(mode_now)" == x509 ]]; }
tb_tls()  { docker exec thingsboard sh -c 'cat /proc/net/tcp /proc/net/tcp6 2>/dev/null | grep -q ":22B3 [0-9A-F:]* 0A "'; }  # 8883 LISTEN

if [[ $1 == status ]]; then
  if mode_on && fw_on; then echo "$MEASURE: on"
  elif ! mode_on && ! fw_on; then echo "$MEASURE: off"
  else echo "$MEASURE: partial (sensor mode $(mode_now), r-cloud 1883 block $(fw_on && echo on || echo off))"; fi
  exit 0
fi
changed=""
if [[ $1 == on ]]; then
  if ! mode_on; then
    tb_tls || { echo "$MEASURE: ERROR: ThingsBoard does not listen on 8883 (docs/deployment.md, MQTT over TLS)" >&2; exit 1; }
    for d in "${SENSORS[@]}"; do
      [[ -s pki/sensors/$d/ca.crt ]] || { echo "$MEASURE: ERROR: pki/sensors/$d/ca.crt missing (run scripts/pki/pki.sh)" >&2; exit 1; }
    done
    snapshot_pubs; set_mode tls; restart_pubs; changed+=" sensors(tls)"
  fi
  if ! fw_on; then nft_on r-cloud || { echo "$MEASURE: ERROR loading the rules on r-cloud" >&2; exit 1; }; changed+=" r-cloud"; fi
else
  if [[ "$(mode_now)" == x509 ]]; then
    echo "$MEASURE: x509 needs TLS, so x509 is switched off first"; security/x509.sh off || exit 1
  fi
  if fw_on; then nft_off r-cloud || { echo "$MEASURE: ERROR removing the rules on r-cloud" >&2; exit 1; }; changed+=" r-cloud"; fi
  if mode_on; then snapshot_pubs; set_mode plain; restart_pubs; changed+=" sensors(plain)"; fi
fi
if [[ -z "$changed" ]]; then echo "$MEASURE: $1 (no change)"; else echo "$MEASURE: $1 (changed:$changed)"; fi
