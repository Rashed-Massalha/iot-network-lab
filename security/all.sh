#!/usr/bin/env bash
# Switches every security measure, or shows them all. Optional group:
#   network     the 9 Phase 5 measures      encryption   the 3 Phase 6 measures
# Usage: security/all.sh on|off|status [network|encryption]
#        (security/apply-state.sh goes back to state.conf)
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
case "${1:-}" in on|off|status) ;; *) echo "usage: security/all.sh on|off|status [network|encryption]" >&2; exit 2;; esac
case "${2:-}" in
  "") list="$MEASURES";; network) list="$NET_MEASURES";; encryption) list="$ENC_MEASURES";;
  *) echo "unknown group '$2' (network or encryption)" >&2; exit 2;;
esac
# Switching off goes in reverse order (x509 before mqtt-tls).
[[ $1 == off ]] && list="$(tr ' ' '\n' <<<"$list" | tac | xargs)"
rc=0
for m in $list; do "security/$m.sh" "$1" || rc=1; done
exit $rc
