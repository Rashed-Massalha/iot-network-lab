#!/usr/bin/env bash
# Replaces the public ThingsBoard demo passwords (sysadmin / tenant / customer)
# with strong random ones, through the ThingsBoard REST API.
#
# - New passwords are generated straight into .env (TB_SYSADMIN_PASSWORD,
#   TB_TENANT_PASSWORD, TB_CUSTOMER_PASSWORD) and are never printed.
# - Idempotent: an account whose .env password already works is skipped.
# - If .env has no strong password yet for an account, one is generated first,
#   then the account is switched from its default password to it.
#
# Usage: scripts/change_tb_passwords.sh
set -euo pipefail
. "$(dirname "$0")/lib.sh"
load_env

gen_pw() { openssl rand -base64 48 | tr -d '/+=\n' | cut -c1-24; }

# set_env KEY VALUE  -> replace or append KEY=VALUE in .env, value never echoed
set_env() {
  local tmp; tmp="$(mktemp)"
  if grep -q "^$1=" "$ENV_FILE"; then
    awk -v k="$1" -v v="$2" 'index($0, k"=")==1 {print k"="v; next} {print}' "$ENV_FILE" > "$tmp"
  else
    cat "$ENV_FILE" > "$tmp"; printf '%s=%s\n' "$1" "$2" >> "$tmp"
  fi
  cat "$tmp" > "$ENV_FILE"; rm -f "$tmp"; chmod 600 "$ENV_FILE"
}

# login_code USER PASS -> HTTP status of /api/auth/login
login_code() {
  local body
  body="$(JQ_P="$2" jq -n --arg u "$1" '{username: $u, password: env.JQ_P}')"
  curl -s -o /dev/null -w '%{http_code}' -X POST "$TB_URL/api/auth/login" \
    -H 'Content-Type: application/json' --data-binary @- <<<"$body"
}

# login_token USER PASS -> JWT
login_token() {
  local body
  body="$(JQ_P="$2" jq -n --arg u "$1" '{username: $u, password: env.JQ_P}')"
  curl -fsS -X POST "$TB_URL/api/auth/login" -H 'Content-Type: application/json' --data-binary @- <<<"$body" | jq -er .token
}

# change ROLE USER DEFAULT_PASSWORD ENV_KEY
change() {
  local role="$1" user="$2" default_pw="$3" key="$4" current
  current="${!key:-}"
  if [[ -n "$current" && "$current" != "$default_pw" && "$current" != \<* ]] \
     && [[ "$(login_code "$user" "$current")" == "200" ]]; then
    echo "  $role ($user): already uses the password in .env -> skipped"
    return 0
  fi
  if [[ "$(login_code "$user" "$default_pw")" != "200" ]]; then
    echo "  $role ($user): neither the .env password nor the default works -> FAILED" >&2
    return 1
  fi
  local new jwt body
  if [[ -n "$current" && "$current" != "$default_pw" && "$current" != \<* ]]; then
    new="$current"                      # .env already holds a generated password: apply it
  else
    new="$(gen_pw)"; set_env "$key" "$new"   # save first, so it is never lost
  fi
  jwt="$(login_token "$user" "$default_pw")"
  body="$(JQ_C="$default_pw" JQ_N="$new" jq -n '{currentPassword: env.JQ_C, newPassword: env.JQ_N}')"
  curl -fsS -o /dev/null -X POST "$TB_URL/api/auth/changePassword" \
    -H "X-Authorization: Bearer $jwt" -H 'Content-Type: application/json' --data-binary @- <<<"$body"
  if [[ "$(login_code "$user" "$new")" == "200" && "$(login_code "$user" "$default_pw")" != "200" ]]; then
    echo "  $role ($user): password changed (stored in .env as $key, ${#new} chars, not shown)"
  else
    echo "  $role ($user): change did not take effect -> FAILED" >&2
    return 1
  fi
}

echo "Changing ThingsBoard demo passwords at $TB_URL"
change sysadmin "${TB_SYSADMIN_USERNAME:-sysadmin@thingsboard.org}" sysadmin TB_SYSADMIN_PASSWORD
change tenant   "${TB_TENANT_USERNAME:-tenant@thingsboard.org}"     tenant   TB_TENANT_PASSWORD
change customer "${TB_CUSTOMER_USERNAME:-customer@thingsboard.org}" customer TB_CUSTOMER_PASSWORD
echo "Done. Read them on the server with:  grep '^TB_.*_PASSWORD=' ~/iot-network-lab/.env"
