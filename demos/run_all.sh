#!/usr/bin/env bash
# Runs the demos (01-10: Phase 5, 11 12 14: Phase 6) one after the other and prints one line per demo at the end.
# Usage: demos/run_all.sh [--quiet] [NN ...]      e.g. demos/run_all.sh --quiet 01 05
cd "$(dirname "$0")"
opt=""; [[ "${1:-}" == --quiet ]] && { opt=--quiet; shift; }
rc=0; res=""
for d in [0-9][0-9]-*.sh; do
  [[ $# -eq 0 || " $* " == *" ${d%%-*} "* ]] || continue
  s=$SECONDS
  if "./$d" $opt; then r=PASS; else r=FAIL; rc=1; fi
  res+="$(printf '  %-24s %s  (%d s)' "${d%.sh}" "$r" $((SECONDS - s)))"$'\n'
done
echo; echo "=== Demos ==="; printf '%s' "$res"; exit $rc
