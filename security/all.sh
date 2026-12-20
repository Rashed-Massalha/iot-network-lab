#!/usr/bin/env bash
# Switches every security measure, or shows them all.
# Usage: security/all.sh on|off|status     (security/apply-state.sh goes back to state.conf)
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
case "${1:-}" in on|off|status) ;; *) echo "usage: security/all.sh on|off|status" >&2; exit 2;; esac
rc=0
for m in $MEASURES; do "security/$m.sh" "$1" || rc=1; done
exit $rc
