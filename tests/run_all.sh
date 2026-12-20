#!/usr/bin/env bash
# Runs every phase's tests in order and prints one summary line per suite.
# Usage: tests/run_all.sh          (Phase 1+ tests need the lab deployed and, from Phase 2, ThingsBoard attached: see lab/README.md)
set -uo pipefail
cd "$(dirname "$0")"
suites=(base.sh phase0.sh)
[[ -x phase1.sh ]] && suites+=(phase1.sh)
[[ -x phase2.sh ]] && suites+=(phase2.sh)
[[ -x phase3.sh ]] && suites+=(phase3.sh)
[[ -x phase4.sh ]] && suites+=(phase4.sh)

declare -A result
rc=0
for s in "${suites[@]}"; do
  echo "================ $s ================"
  if ./"$s"; then result[$s]=PASS; else result[$s]=FAIL; rc=1; fi
done

echo
echo "================ Summary ================"
for s in "${suites[@]}"; do printf '  %-12s %s\n' "$s" "${result[$s]}"; done
exit $rc
