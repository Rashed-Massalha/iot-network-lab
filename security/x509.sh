#!/usr/bin/env bash
# x509 (Phase 6): every sensor logs in with its own client certificate (pki/sensors/<device>/,
# CN = device name) instead of its access token. Needs mqtt-tls on.
#   on:  mode file -> x509; in ThingsBoard each device's credentials become "X.509 certificate"
#        with the PEM of its own certificate (REST: POST /api/device/credentials); every sensor
#        reconnects once with --cert/--key and no token
#   off: credentials back to "access token" with the SAME token as before (from the git-ignored
#        sensors/tokens/<device>.token); mode -> tls; every sensor reconnects once
#   refresh: after scripts/pki/pki.sh renew/rekey, load the new certificates into ThingsBoard
# Tokens and keys are never printed and never on a command line.
# Devices revoked with security/revoke.sh (secrets/revoked.list) are left alone (Phase 7).
# Usage: security/x509.sh on|off|status|refresh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
MEASURE=x509
case "${1:-}" in on|off|status|refresh) ;; *) echo "usage: security/x509.sh on|off|status|refresh" >&2; exit 2;; esac

# creds DEVICE -> "<type> <device id>"; the credentials JSON is kept in $TMPD/<device>.json
TMPD="$(mktemp -d)"; trap 'rm -rf "$TMPD"' EXIT
_creds() {
  local id; id="$(tb_device_id "$1")" || return 1
  tb_api GET "/api/device/$id/credentials" > "$TMPD/$1.json" || return 1
  echo "$1 $(jq -r .credentialsType "$TMPD/$1.json")"
}
_to_x509() {
  local crt="pki/sensors/$1/client.crt"
  [[ -s $crt ]] || { echo "no certificate $crt (scripts/pki/pki.sh)" >&2; return 1; }
  jq --rawfile pem "$crt" '.credentialsType = "X509_CERTIFICATE" | .credentialsId = null | .credentialsValue = $pem' "$TMPD/$1.json" \
    | tb_api POST /api/device/credentials | jq -e '.credentialsType == "X509_CERTIFICATE"' >/dev/null
}
_to_token() {
  local f="sensors/tokens/$1.token"
  [[ -s $f ]] || { echo "no token file $f (scripts/provision_tb.sh)" >&2; return 1; }
  jq --rawfile t "$f" '.credentialsType = "ACCESS_TOKEN" | .credentialsId = ($t | gsub("\\s"; "")) | .credentialsValue = null' "$TMPD/$1.json" \
    | tb_api POST /api/device/credentials | jq -e '.credentialsType == "ACCESS_TOKEN"' >/dev/null
}
# certificate in ThingsBoard = the one in pki/? (compared without PEM markers and line breaks)
_same_cert() {
  [[ "$(jq -r .credentialsValue "$TMPD/$1.json" | grep -v -- '-----' | tr -d '\r\n')" == \
     "$(grep -v -- '-----' "pki/sensors/$1/client.crt" | tr -d '\r\n')" ]]
}
_refresh() { _same_cert "$1" && return 0; _to_x509 "$1" && echo "$1"; }

TB_JWT="$(tb_login)" || { echo "$MEASURE: ERROR: cannot log in to ThingsBoard" >&2; exit 1; }
export TB_JWT
LIVE=(); for d in "${SENSORS[@]}"; do is_revoked "$d" || LIVE+=("$d"); done
st="$(parallel _creds "${LIVE[@]}")" || { echo "$MEASURE: ERROR reading device credentials" >&2; exit 1; }
n_x="$(grep -c ' X509_CERTIFICATE$' <<<"$st")"; n_all=${#LIVE[@]}
mode="$(mode_now)"

case $1 in
status)
  if [[ $mode == x509 && $n_x == "$n_all" ]]; then echo "$MEASURE: on"
  elif [[ $mode != x509 && $n_x == 0 ]]; then echo "$MEASURE: off"
  else echo "$MEASURE: partial (sensor mode $mode, $n_x of $n_all devices with X.509 credentials)"; fi;;
on)
  if [[ $mode == x509 && $n_x == "$n_all" ]]; then echo "$MEASURE: on (no change)"; exit 0; fi
  if [[ $mode != tls && $mode != x509 ]] || [[ "$(security/mqtt-tls.sh status)" != "mqtt-tls: on" ]]; then
    echo "$MEASURE: refused: X.509 needs MQTT over TLS. Run security/mqtt-tls.sh on first." >&2; exit 1
  fi
  todo="$(awk '$2 != "X509_CERTIFICATE" {print $1}' <<<"$st")"
  snapshot_pubs; set_mode x509
  if [[ -n "$todo" ]] && ! parallel _to_x509 $todo; then echo "$MEASURE: ERROR setting X.509 credentials" >&2; restart_pubs; exit 1; fi
  restart_pubs
  echo "$MEASURE: on (changed: $(wc -w <<<"$todo") devices to X.509, sensors(x509))";;
off)
  if [[ $mode != x509 && $n_x == 0 ]]; then echo "$MEASURE: off (no change)"; exit 0; fi
  todo="$(awk '$2 == "X509_CERTIFICATE" {print $1}' <<<"$st")"
  snapshot_pubs; [[ $mode == x509 ]] && set_mode tls
  if [[ -n "$todo" ]] && ! parallel _to_token $todo; then echo "$MEASURE: ERROR restoring access tokens" >&2; restart_pubs; exit 1; fi
  restart_pubs
  echo "$MEASURE: off (changed: $(wc -w <<<"$todo") devices back to their access tokens, sensors($(mode_now)))";;
refresh)
  [[ $n_x == 0 ]] && { echo "$MEASURE: off; nothing to refresh"; exit 0; }
  snapshot_pubs; ch="$(parallel _refresh $(awk '$2 == "X509_CERTIFICATE" {print $1}' <<<"$st"))" || { echo "$MEASURE: ERROR" >&2; exit 1; }
  restart_pubs; echo "$MEASURE: refreshed: ${ch:-nothing changed}";;
esac
