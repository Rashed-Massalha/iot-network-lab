#!/usr/bin/env bash
# Base environment tests (from the initial setup):
#   1. scripts/test_telemetry.sh  (MQTT -> ThingsBoard, wrong token refused, health)
#   2. containerlab smoke test    (lab-test/test.clab.yml: deploy, ping, destroy)
# The smoke-test lab ("smoke-test") is independent of the main lab ("iot") and can
# run while it is up.
# Usage: tests/base.sh
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_env
cd "$PROJECT_DIR"

section "Telemetry test (scripts/test_telemetry.sh 24.5)"
if out="$(scripts/test_telemetry.sh 24.5 2>&1)"; then
  pass "test_telemetry.sh: $(echo "$out" | tail -1)"
else
  echo "$out" | sed 's/^/    /'
  fail "test_telemetry.sh failed"
fi

section "Containerlab smoke test (lab-test/test.clab.yml)"
cd lab-test
containerlab destroy -t test.clab.yml --cleanup >/dev/null 2>&1 || true
if containerlab deploy -t test.clab.yml >/dev/null 2>&1; then
  pass "smoke-test lab deployed"
  check "n1 (10.0.0.1) pings n2 (10.0.0.2)" docker exec clab-smoke-test-n1 ping -c 3 -W 2 10.0.0.2
else
  fail "smoke-test lab failed to deploy"
fi
containerlab destroy -t test.clab.yml --cleanup >/dev/null 2>&1
left="$(docker ps -a --filter label=containerlab=smoke-test --format '{{.Names}}' | wc -l)"
[[ "$left" -eq 0 ]] && pass "smoke-test lab destroyed, no containers left" || fail "$left smoke-test containers left"

summary "Base"
