#!/usr/bin/env bash
# Demo 18, default passwords: the three accounts every ThingsBoard install starts with
# (sysadmin@thingsboard.org / sysadmin, tenant@thingsboard.org / tenant,
# customer@thingsboard.org / customer) are the first thing an attacker tries.
#   BEFORE (a fresh install, not shown live): all three log in.
#   NOW: scripts/change_tb_passwords.sh (Phase 0) set strong passwords from .env: all three are
#     refused through the REST API. Each wrong try counts toward login-lockout, so the demo
#     logs in correctly afterwards, which resets the counters.
# Usage: demos/18-default-passwords.sh [--quiet]
. "$(dirname "$0")/lib.sh"
title "ThingsBoard default passwords"
try() { JQ_P="$2" jq -n --arg u "$1" '{username: $u, password: env.JQ_P}' \
          | curl -s -o /dev/null -w '%{http_code}' -X POST "$TB_URL/api/auth/login" -H 'Content-Type: application/json' --data-binary @-; }
say "An attacker who can reach the login page tries the install defaults."
for a in sysadmin@thingsboard.org:sysadmin tenant@thingsboard.org:tenant customer@thingsboard.org:customer; do
  code="$(try "${a%%:*}" "${a#*:}")"
  [[ $code == 401 ]] && pass "${a%%:*} with the default password '${a#*:}' is refused (HTTP $code)" || fail "${a%%:*} / ${a#*:}: HTTP $code"
done
say "The real passwords (in .env only) still work; a successful login resets the failed-login counter."
for v in SYSADMIN TENANT CUSTOMER; do
  u="TB_${v}_USERNAME"; p="TB_${v}_PASSWORD"
  [[ -n "${!u:-}" && -n "${!p:-}" ]] || continue
  tb_user_login "${!u}" "$p" >/dev/null && pass "${!u} logs in with its password from .env" || fail "${!u} cannot log in with its .env password"
done
