#!/usr/bin/env bash
# revoke (Phase 7, action): revoke one sensor's credentials in ThingsBoard.
#   DEVICE          the device's credentials become a random access token that is not stored
#                   anywhere. With x509 on this removes its certificate (ThingsBoard matches the
#                   certificate itself and has no revocation list); with x509 off it replaces
#                   the token the sensor has. Either way the sensor's next login is refused.
#   DEVICE restore  credentials back to what the sensor uses: its certificate from pki/ when the
#                   sensors are in x509 mode, else its token from sensors/tokens/
#   DEVICE status   revoked or not
# The device is listed in the git-ignored secrets/revoked.list until "restore", so x509.sh (and
# apply-state.sh after a redeploy) does not put its certificate back. ThingsBoard closes the device's open MQTT session when
# its credentials change (Phase 7 check, tests/phase7.sh and demo 13); security/quarantine.sh
# cuts a device off at the network in any case.
# Usage: security/revoke.sh DEVICE [restore|status]
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
DEV=${1:-}; CMD=${2:-revoke}
[[ -n "$DEV" && "$CMD" =~ ^(revoke|restore|status)$ ]] || { echo "usage: security/revoke.sh DEVICE [restore|status]" >&2; exit 2; }
grep -qE "^$DEV[[:space:]]" sensors/devices.conf || { echo "unknown device $DEV (sensors/devices.conf)" >&2; exit 2; }
TB_JWT="$(tb_login)" || { echo "revoke: ERROR: cannot log in to ThingsBoard" >&2; exit 1; }
export TB_JWT
id="$(tb_device_id "$DEV")" || { echo "revoke: ERROR: device $DEV not in ThingsBoard" >&2; exit 1; }
CRED="$(tb_api GET "/api/device/$id/credentials")" || exit 1
type="$(jq -r .credentialsType <<<"$CRED")"
TOKF="sensors/tokens/$DEV.token"; CRT="pki/sensors/$DEV/client.crt"
strip() { grep -v -- '-----' | tr -d '\r\n'; }
# what the sensor itself would log in with right now
expected() { [[ "$(mode_now)" == x509 ]] && echo x509 || echo token; }
matches() {   # credentials in ThingsBoard = what the sensor uses?
  if [[ "$(expected)" == x509 ]]; then
    [[ $type == X509_CERTIFICATE && "$(jq -r .credentialsValue <<<"$CRED" | strip)" == "$(strip < "$CRT")" ]]
  else
    [[ $type == ACCESS_TOKEN && "$(jq -r .credentialsId <<<"$CRED")" == "$(tr -d ' \r\n' < "$TOKF")" ]]
  fi
}

case $CMD in
status)
  if matches; then echo "revoke $DEV: not revoked ($type, as the sensor uses)"; else echo "revoke $DEV: revoked (credentials in ThingsBoard do not match the sensor's)"; fi;;
revoke)
  matches || { ( umask 077; mkdir -p "${REVOKED_LIST%/*}"; is_revoked "$DEV" || echo "$DEV" >> "$REVOKED_LIST" ); echo "revoke $DEV: revoked (no change)"; exit 0; }
  RND="$(openssl rand -hex 16)" jq '.credentialsType = "ACCESS_TOKEN" | .credentialsValue = null | .credentialsId = env.RND' <<<"$CRED" \
    | tb_api POST /api/device/credentials | jq -e '.credentialsType == "ACCESS_TOKEN"' >/dev/null \
    || { echo "revoke $DEV: ERROR saving credentials" >&2; exit 1; }
  ( umask 077; mkdir -p "${REVOKED_LIST%/*}"; is_revoked "$DEV" || echo "$DEV" >> "$REVOKED_LIST" )
  echo "revoke $DEV: revoked (was $type; now a random access token nobody knows; listed in secrets/revoked.list)";;
restore)
  unlist() { [[ -r "$REVOKED_LIST" ]] && { grep -vx -- "$DEV" "$REVOKED_LIST" > "$REVOKED_LIST.new"; mv "$REVOKED_LIST.new" "$REVOKED_LIST"; }; return 0; }
  matches && { is_revoked "$DEV" && unlist; echo "revoke $DEV: not revoked (no change)"; exit 0; }
  if [[ "$(expected)" == x509 ]]; then
    jq --rawfile pem "$CRT" '.credentialsType = "X509_CERTIFICATE" | .credentialsId = null | .credentialsValue = $pem' <<<"$CRED"
  else
    jq --rawfile t "$TOKF" '.credentialsType = "ACCESS_TOKEN" | .credentialsId = ($t | gsub("\\s"; "")) | .credentialsValue = null' <<<"$CRED"
  fi | tb_api POST /api/device/credentials >/dev/null || { echo "revoke $DEV: ERROR restoring credentials" >&2; exit 1; }
  unlist
  echo "revoke $DEV: restored ($(expected) as the sensor uses; it logs in again at its next attempt)";;
esac
