#!/usr/bin/env bash
# Shared helpers for tests/*.sh. Source it, don't run it.
# Each test calls pass/fail; summary prints the total and sets the exit code.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/lib.sh"

T_PASS=0; T_FAIL=0
pass() { printf '  PASS  %s\n' "$*"; T_PASS=$((T_PASS+1)); }
fail() { printf '  FAIL  %s\n' "$*"; T_FAIL=$((T_FAIL+1)); }
check() {  # check "description" command...   -> PASS if the command succeeds
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then pass "$d"; else fail "$d"; fi
}
section() { printf '\n[%s]\n' "$*"; }
summary() {
  printf '\n%s: %d passed, %d failed\n' "${1:-Result}" "$T_PASS" "$T_FAIL"
  [[ $T_FAIL -eq 0 ]]
}
