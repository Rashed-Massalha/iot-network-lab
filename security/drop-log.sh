#!/usr/bin/env bash
# Shows the drop log of one or all firewalled routers (written while drop-logging is on).
# Usage: security/drop-log.sh [r-home|r-factory|r-farm|r-cloud|all] [LINES]   (default: all 10)
#        security/drop-log.sh -f r-home                                       (follow)
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
if [[ "${1:-}" == -f ]]; then exec docker exec -i "$(c "${2:?router name}")" tail -n 5 -F /var/log/iot-drops.log; fi
R="${1:-all}"; [[ $R == all ]] && R="$FW_ROUTERS"
for r in $R; do
  echo "== $r"
  sh_node "$r" "tail -n ${2:-10} /var/log/iot-drops.log 2>/dev/null" || echo "(no log yet)"
done
