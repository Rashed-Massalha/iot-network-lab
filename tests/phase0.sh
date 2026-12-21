#!/usr/bin/env bash
# Phase 0 checks: repo layout, docs, ThingsBoard passwords, pinned images, no secrets in git.
# Usage: tests/phase0.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_env
cd "$PROJECT_DIR"

FRR_IMAGE="quay.io/frrouting/frr:10.7.1"

section "Repo layout"
for d in lab configs/frr sensors security demos tests docs/phases lab-test scripts thingsboard; do
  check "folder $d/ exists" test -d "$d"
done

section "Docs"
for f in docs/design.md docs/phases/README.md docs/phases/phase-00-prep.md docs/thingsboard-guide.md \
         docs/CHANGELOG.md docs/deployment.md docs/problems.md; do
  check "$f exists and is not empty" test -s "$f"
done

section "ThingsBoard passwords"
login_code() {  # the password goes to jq through the environment and to curl on stdin (not visible in ps)
  JQ_P="$2" jq -n --arg u "$1" '{username: $u, password: env.JQ_P}' \
    | curl -s -o /dev/null -w '%{http_code}' -X POST "$TB_URL/api/auth/login" \
        -H 'Content-Type: application/json' --data-binary @-
}
for role in sysadmin tenant customer; do
  user="$role@thingsboard.org"
  code="$(login_code "$user" "$role")"
  [[ "$code" == 401 ]] && pass "default login $user / $role refused (HTTP $code)" \
                       || fail "default login $user / $role gave HTTP $code, expected 401"
  key="TB_${role^^}_PASSWORD"
  code="$(login_code "$user" "${!key:-}")"
  [[ "$code" == 200 ]] && pass "$user logs in with $key from .env" \
                       || fail "$user with $key from .env gave HTTP $code, expected 200"
done

section "Pinned images"
for img in "$FRR_IMAGE" alpine:3.22 eclipse-mosquitto:2; do
  check "image $img present" docker image inspect "$img"
done

section "Secrets stay out of git"
tracked_env="$(git ls-files | grep -E '(^|/)\.env$|\.pem$|\.key$' || true)"
[[ -z "$tracked_env" ]] && pass "no .env / key files tracked by git" || fail "tracked secret files: $tracked_env"
leak=0
for key in POSTGRES_PASSWORD TB_SYSADMIN_PASSWORD TB_TENANT_PASSWORD TB_CUSTOMER_PASSWORD TEST_DEVICE_TOKEN; do
  val="${!key:-}"
  [[ ${#val} -ge 8 ]] && git grep -qF -- "$val" && { leak=1; echo "    value of $key found in a tracked file"; }
done
[[ $leak -eq 0 ]] && pass "no .env secret value appears in tracked files" || fail "secret value found in tracked files"

summary "Phase 0"
