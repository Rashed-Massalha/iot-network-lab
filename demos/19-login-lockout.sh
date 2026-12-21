#!/usr/bin/env bash
# Demo 19, login-lockout: password guessing against a ThingsBoard account.
# Uses a dedicated test account (lockout-test@lab.local, customer "Test accounts", no devices,
# password TB_LOCKOUT_TEST_PASSWORD in .env), never the tenant administrator the scripts need.
#   BEFORE: unlimited guesses; after 6 wrong passwords the right one still works; a 7-character
#     password is accepted.
#   AFTER: 5 wrong passwords are allowed, the 6th locks the account: even the right password is
#          refused (ThingsBoard locks when the count goes ABOVE maxFailedLoginAttempts = 5)
#     until an administrator unlocks it (security/login-lockout.sh unlock EMAIL); passwords
#     shorter than 12 characters are rejected.
# Usage: demos/19-login-lockout.sh [--quiet]
. "$(dirname "$0")/lib.sh"
. "$PROJECT_DIR/demos/lib7.sh"          # after lib.sh (it sets PROJECT_DIR and cd's there)
title "password guessing and account lockout"
U=lockout-test@lab.local; PWV=TB_LOCKOUT_TEST_PASSWORD
SHORT_PW="Ab3$(openssl rand -hex 2)"          # 7 characters, made up for this run, never stored
try() { JQ_P="$1" jq -n --arg u "$U" '{username: $u, password: env.JQ_P}' \
          | curl -s -w '\n%{http_code}' -X POST "$TB_URL/api/auth/login" -H 'Content-Type: application/json' --data-binary @-; }
code_of() { tail -1 <<<"$1"; }
msg_of() { head -1 <<<"$1" | jq -r '.message // empty' 2>/dev/null; }
guess() { local i r; for i in $(seq 1 "$1"); do r="$(try "wrong-guess-$i-$RANDOM")"; done; echo "$1 wrong passwords, last answer: HTTP $(code_of "$r") $(msg_of "$r")" | show; }
right() { try "${!PWV}"; }
# change_pw OLD_VAR_OR_VALUE NEW -> HTTP code (as the test user)
change_pw() {
  local jwt; jwt="$(JQ_P="$1" jq -n --arg u "$U" '{username: $u, password: env.JQ_P}' \
    | curl -fsS -X POST "$TB_URL/api/auth/login" -H 'Content-Type: application/json' --data-binary @- | jq -r .token)" || return 1
  JQ_C="$1" JQ_N="$2" jq -n '{currentPassword: env.JQ_C, newPassword: env.JQ_N}' \
    | curl -s -o /dev/null -w '%{http_code}' -X POST "$TB_URL/api/auth/changePassword" -H "X-Authorization: Bearer $jwt" \
        -H 'Content-Type: application/json' --data-binary @-
}
cleanup_demo() { security/login-lockout.sh unlock $U >/dev/null 2>&1; [[ -n "${CHANGED:-}" ]] && change_pw "$SHORT_PW" "${!PWV}" >/dev/null; }
scripts/tb_test_user.sh >/dev/null || { fail "cannot create the test account (scripts/tb_test_user.sh)"; exit 1; }
load_env

say "No lockout: an attacker can guess as often as they like."
need login-lockout=off
guess 6
r="$(right)"; [[ $(code_of "$r") == 200 ]] && pass "BEFORE: after 6 wrong guesses the right password still logs in" || fail "BEFORE: right password gives HTTP $(code_of "$r") $(msg_of "$r")"
code="$(change_pw "${!PWV}" "$SHORT_PW")"
if [[ $code == 200 ]]; then CHANGED=1; pass "BEFORE: a 7-character password is accepted"; change_pw "$SHORT_PW" "${!PWV}" >/dev/null && CHANGED=""
else fail "BEFORE: a 7-character password gives HTTP $code"; fi

say "Lockout on: 5 wrong passwords in a row are allowed, the 6th locks the account. Minimum password length 12."
need login-lockout=on
guess 6
r="$(right)"
[[ $(code_of "$r") != 200 ]] && pass "AFTER: the account is locked: even the right password is refused (HTTP $(code_of "$r") $(msg_of "$r"))" || fail "AFTER: the right password still logs in after 6 wrong ones"
security/login-lockout.sh unlock $U | show
r="$(right)"; [[ $(code_of "$r") == 200 ]] && pass "AFTER: unlocked by the administrator, the right password works again" || fail "AFTER unlock: HTTP $(code_of "$r") $(msg_of "$r")"
code="$(change_pw "${!PWV}" "$SHORT_PW")"
if [[ $code != 200 ]]; then pass "AFTER: a 7-character password is rejected (HTTP $code)"; else CHANGED=1; fail "AFTER: a 7-character password is accepted"; fi
