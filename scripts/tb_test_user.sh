#!/usr/bin/env bash
# Creates (once) the ThingsBoard account used by demo 19 and tests/phase7.sh for the lockout
# check: lockout-test@lab.local in customer "Test accounts" (no devices, no dashboards). Its
# password is TB_LOCKOUT_TEST_PASSWORD in .env (random, 24 characters, made here if missing).
# A wrong-password test against this account can never lock out an account the scripts need.
# Idempotent. Usage: scripts/tb_test_user.sh
. "$(dirname "${BASH_SOURCE[0]}")/../security/lib.sh"
load_env
U=lockout-test@lab.local; CUST="Test accounts"; PWV=TB_LOCKOUT_TEST_PASSWORD
TB_JWT="$(tb_login)" || exit 1; export TB_JWT
if [[ -z "${!PWV:-}" ]]; then
  env_new_password "$PWV"; echo "tb_test_user: $PWV added to .env"
fi
cid="$(tb_api GET "/api/tenant/customers?customerTitle=$(jq -rn --arg v "$CUST" '$v|@uri')" 2>/dev/null | jq -r '.id.id // empty')"
if [[ -z "$cid" ]]; then
  cid="$(jq -n --arg t "$CUST" '{title: $t}' | tb_api POST /api/customer | jq -r .id.id)" || exit 1
  echo "tb_test_user: customer '$CUST' created"
fi
uid="$(tb_api GET "/api/customer/$cid/users?pageSize=100&page=0" | jq -r --arg e "$U" '.data[] | select(.email == $e) | .id.id')"
if [[ -z "$uid" ]]; then
  uid="$(jq -n --arg e "$U" --arg c "$cid" '{email: $e, authority: "CUSTOMER_USER", customerId: {entityType: "CUSTOMER", id: $c},
          firstName: "Lockout", lastName: "Test"}' | tb_api POST "/api/user?sendActivationMail=false" | jq -r .id.id)" || exit 1
  link="$(tb_api GET "/api/user/$uid/activationLink")" || exit 1
  tok="${link##*activateToken=}"
  JQ_P="${!PWV}" jq -n --arg t "$tok" '{activateToken: $t, password: env.JQ_P}' \
    | curl -fsS -X POST "$TB_URL/api/noauth/activate?sendActivationMail=false" -H 'Content-Type: application/json' --data-binary @- >/dev/null \
    || { echo "tb_test_user: ERROR activating $U" >&2; exit 1; }
  echo "tb_test_user: $U created"
else
  echo "tb_test_user: $U exists (no change)"
fi
