#!/usr/bin/env bash
# login-lockout (Phase 7, ThingsBoard): system security settings (system administrator,
# REST /api/admin/securitySettings; UI: Settings -> Security -> General):
#   passwordPolicy.minimumLength   12   (ThingsBoard default 6)
#   maxFailedLoginAttempts         5    (default empty = unlimited): 5 wrong passwords in a row are
#                                        allowed, the 6th locks (measured: ThingsBoard locks when the
#                                        count goes above the setting). A locked account stays disabled
#                                        until an administrator enables it again; a right password
#                                        before that resets the count
#   off: the ThingsBoard defaults (6, unlimited)
# Applies to every account, also the tenant administrator the scripts use and the system
# administrator. Unlock: docs/thingsboard-guide.md (section 3.10) or "unlock EMAIL" below.
# Usage: security/login-lockout.sh on|off|status
#        security/login-lockout.sh unlock EMAIL     (customer users; uses the tenant account)
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_env
MEASURE=login-lockout
MIN_LEN=12; MAX_FAILED=5
DEF_MIN_LEN=6
case "${1:-}" in on|off|status|unlock) ;; *) echo "usage: security/$MEASURE.sh on|off|status|unlock EMAIL" >&2; exit 2;; esac

if [[ $1 == unlock ]]; then
  [[ -n "${2:-}" ]] || { echo "usage: security/$MEASURE.sh unlock EMAIL" >&2; exit 2; }
  TB_JWT="$(tb_login)" || exit 1; export TB_JWT
  uid="$(tb_api GET "/api/users?pageSize=100&page=0&textSearch=$(jq -rn --arg v "$2" '$v|@uri')" \
           | jq -er --arg e "$2" '.data[] | select(.email == $e) | .id.id')" || { echo "user $2 not found" >&2; exit 1; }
  tb_api POST "/api/user/$uid/userCredentialsEnabled?userCredentialsEnabled=true" </dev/null >/dev/null \
    && echo "$MEASURE: $2 enabled again" || { echo "$MEASURE: ERROR: could not enable $2" >&2; exit 1; }
  exit 0
fi

TB_SYS_JWT="$(tb_sys_login)" || { echo "$MEASURE: ERROR: cannot log in as system administrator" >&2; exit 1; }
export TB_SYS_JWT
S="$(tb_sys_api GET /api/admin/securitySettings)" || { echo "$MEASURE: ERROR reading security settings" >&2; exit 1; }
len="$(jq -r '.passwordPolicy.minimumLength // ""' <<<"$S")"
max="$(jq -r '.maxFailedLoginAttempts // ""' <<<"$S")"
save() {  # save MIN_LEN MAX_FAILED("" = unlimited)
  jq --argjson l "$1" --arg m "$2" '.passwordPolicy.minimumLength = $l
        | .maxFailedLoginAttempts = (if $m == "" then null else ($m | tonumber) end)' <<<"$S" \
    | tb_sys_api POST /api/admin/securitySettings >/dev/null
}

case $1 in
status)
  if [[ $len == "$MIN_LEN" && $max == "$MAX_FAILED" ]]; then echo "$MEASURE: on (password min $len, locked at failed login $((max + 1)))"
  elif [[ $len == "$DEF_MIN_LEN" && -z $max ]]; then echo "$MEASURE: off"
  else echo "$MEASURE: partial (password min $len, max failed logins '${max}')"; fi;;
on)
  if [[ $len == "$MIN_LEN" && $max == "$MAX_FAILED" ]]; then echo "$MEASURE: on (no change)"; exit 0; fi
  save "$MIN_LEN" "$MAX_FAILED" && echo "$MEASURE: on (changed: security settings)" || { echo "$MEASURE: ERROR saving" >&2; exit 1; };;
off)
  if [[ $len == "$DEF_MIN_LEN" && -z $max ]]; then echo "$MEASURE: off (no change)"; exit 0; fi
  save "$DEF_MIN_LEN" "" && echo "$MEASURE: off (changed: security settings)" || { echo "$MEASURE: ERROR saving" >&2; exit 1; };;
esac
