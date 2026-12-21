#!/usr/bin/env bash
# Runs every phase's tests in order and prints one summary line per suite.
# Phases 0-4 check the open network (for example pings between VLANs must work), so they run
# with all security measures OFF. Phase 5 switches the network measures itself, with the
# Phase 6 and 7 measures OFF. Phase 6 checks the Phase 5-6 measures ON with the Phase 7
# measures OFF. Phase 7 then checks everything ON. At the end (also after Ctrl-C)
# security/state.conf is restored.
#
# Usage: tests/run_all.sh      (lab deployed, ThingsBoard attached: see lab/README.md)
set -uo pipefail
cd "$(dirname "$0")"
open=(base.sh phase0.sh phase1.sh phase2.sh phase3.sh phase4.sh)
secured=(phase5.sh phase6.sh phase7.sh)

declare -A result
rc=0
restore() { echo; echo "================ restore security/state.conf ================"; ../security/apply-state.sh; }
trap 'restore; exit 130' INT TERM
run() { echo "================ $1 ================"; if ./"$1"; then result[$1]=PASS; else result[$1]=FAIL; rc=1; fi; }

echo "================ security measures OFF for phases 0-4 ================"
../security/all.sh off || rc=1
for s in "${open[@]}"; do run "$s"; done
for s in "${secured[@]}"; do run "$s"; done
restore || rc=1

echo
echo "================ Summary ================"
for s in "${open[@]}" "${secured[@]}"; do printf '  %-12s %s\n' "$s" "${result[$s]}"; done
exit $rc
