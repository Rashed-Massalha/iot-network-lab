#!/usr/bin/env bash
# Puts every measure into the state written in security/state.conf. Idempotent.
# Run it after every lab deploy: deploy -> lab/attach-thingsboard.sh -> security/apply-state.sh
# Usage: security/apply-state.sh [--check]     (--check only compares, changes nothing)
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
rc=0
order="$MEASURES"
# measures that must go off are switched off first, in reverse order (x509 before mqtt-tls)
[[ "${1:-}" == --check ]] || order="$(for m in $(tr ' ' '\n' <<<"$MEASURES" | tac); do [[ "$(wanted "$m")" == off ]] && echo "$m"; done | xargs) \
$(for m in $MEASURES; do [[ "$(wanted "$m")" == off ]] || echo "$m"; done | xargs)"
for m in $order; do
  w="$(wanted "$m")"
  [[ $w == on || $w == off ]] || { echo "ERROR: $STATE_CONF has no 'on' or 'off' for $m" >&2; rc=1; continue; }
  if [[ "${1:-}" == --check ]]; then
    s="$("security/$m.sh" status)"
    if [[ "$s" == "$m: $w"* ]]; then echo "ok   $s"; else echo "DIFF $s (wanted: $w)"; rc=1; fi
  else
    "security/$m.sh" "$w" || rc=1
  fi
done
exit $rc
