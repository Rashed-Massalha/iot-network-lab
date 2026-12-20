#!/usr/bin/env bash
# drop-logging (r-home, r-factory, r-farm, r-cloud): every dropped packet is logged with the
# router and the rule, at most 10 lines/s per rule. The kernel hands the packets to ulogd
# (NFLOG group 5), which writes /var/log/iot-drops.log inside the router.
# Read it with security/drop-log.sh. Switching off keeps the log file.
# Usage: security/drop-logging.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
MEASURE=drop-logging
case "${1:-}" in on|off|status) ;; *) echo "usage: security/drop-logging.sh on|off|status" >&2; exit 2;; esac
need_lab $FW_ROUTERS
is_on() { sh_node "$1" "test -e $LOG_FLAG && pidof ulogd >/dev/null"; }
turn_on() {
  sh_node "$1" "pkill -f '[d]rop-logger.sh'; pkill ulogd; touch $LOG_FLAG"
  docker exec -d "$(c "$1")" /usr/local/bin/drop-logger.sh || return 1
  fill_logs "$1" || return 1
  flush_conntrack "$1"
  local i; for i in 1 2 3 4 5 6 7 8 9 10; do is_on "$1" && return 0; sleep 0.2; done; return 1; }
turn_off() {
  sh_node "$1" "rm -f $LOG_FLAG; pkill -f '[d]rop-logger.sh'; pkill ulogd; true"
  on_node "$1" nft -s list ruleset inet \
    | awk '$1 == "table" {t = $3} $1 == "chain" && $2 ~ /^log_/ {print "flush chain inet", t, $2}' \
    | docker exec -i "$(c "$1")" nft -f - || return 1
  flush_conntrack "$1"; }
run_toggle "$1" is_on turn_on turn_off $FW_ROUTERS
