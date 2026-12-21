#!/usr/bin/env bash
# quarantine (Phase 7, action, not a toggle): cut one device off at the network at once,
# whatever ThingsBoard does with its open session.
#   on:  its address goes into the set of the nftables table iot_quarantine on its site router
#        and on r-cloud: everything from and to it is dropped (forwarded traffic, and traffic
#        to the router itself), logged as "<router> quarantine/drop" when drop-logging is on;
#        then its tracked connections are deleted (conntrack -D)
#   off: address removed (the table goes when the set is empty); the device reconnects by itself
# Not in state.conf: a quarantine is a reaction to an incident. A redeploy ends it.
# Usage: security/quarantine.sh DEVICE on|off|status
#        security/quarantine.sh list
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
TABLE=iot_quarantine
usage() { echo "usage: security/quarantine.sh DEVICE on|off|status  |  security/quarantine.sh list" >&2; exit 2; }

list_on() { on_node "$1" nft list set inet $TABLE hosts 2>/dev/null | grep -oE '([0-9]+\.){3}[0-9]+' | xargs; }
if [[ "${1:-}" == list ]]; then
  for r in $FW_ROUTERS; do echo "$r: $(list_on "$r")"; done; exit 0
fi
DEV=${1:-}; CMD=${2:-}
[[ -n "$DEV" && "$CMD" =~ ^(on|off|status)$ ]] || usage
read -r IP SITE < <(awk -v d="$DEV" '!/^[[:space:]]*#/ && $1 == d {print $4, $2}' sensors/devices.conf)
[[ -n "${IP:-}" ]] || { echo "unknown device $DEV (sensors/devices.conf)" >&2; exit 2; }
SITE_ROUTER="r-$(tr 'A-Z' 'a-z' <<<"$SITE")"
NODES="$SITE_ROUTER r-cloud"
need_lab $NODES

table_rules() {
  cat <<'EOF'
table inet iot_quarantine {
  set hosts { type ipv4_addr; }
  chain forward {
    type filter hook forward priority filter - 10; policy accept;
    ip saddr @hosts goto drop_q
    ip daddr @hosts goto drop_q
  }
  chain input {
    type filter hook input priority filter - 10; policy accept;
    ip saddr @hosts goto drop_q
  }
  chain drop_q { jump log_drop; counter drop; }
  chain log_drop { }
}
EOF
}
is_in() { [[ " $(list_on "$1" | tr '\n' ' ') " == *" $IP "* ]]; }
q_on() {
  local r=$1
  if ! on_node "$r" nft list table inet $TABLE >/dev/null 2>&1; then
    table_rules | docker exec -i "$(c "$r")" nft -f - || return 1
    if logging_on "$r"; then fill_logs "$r" || return 1; fi
  fi
  on_node "$r" nft add element inet $TABLE hosts "{ $IP }" || return 1
  on_node "$r" conntrack -D -s "$IP" >/dev/null 2>&1; on_node "$r" conntrack -D -d "$IP" >/dev/null 2>&1
  return 0
}
q_off() {
  local r=$1
  on_node "$r" nft delete element inet $TABLE hosts "{ $IP }" || return 1
  [[ -n "$(list_on "$r")" ]] || on_node "$r" nft delete table inet $TABLE
}
_state() { if is_in "$1"; then echo "$1 on"; else echo "$1 off"; fi; }

st="$(parallel _state $NODES)"; n_on="$(grep -c ' on$' <<<"$st")"
case $CMD in
status)
  if [[ $n_on == 2 ]]; then echo "quarantine $DEV ($IP): on"
  elif [[ $n_on == 0 ]]; then echo "quarantine $DEV ($IP): off"
  else echo "quarantine $DEV ($IP): partial ($(xargs <<<"$st"))"; fi;;
on)
  todo="$(awk '$2 == "off" {print $1}' <<<"$st")"
  [[ -z "$todo" ]] && { echo "quarantine $DEV ($IP): on (no change)"; exit 0; }
  parallel q_on $todo >/dev/null && echo "quarantine $DEV ($IP): on (changed: $(xargs <<<"$todo"))" \
    || { echo "quarantine $DEV: ERROR on $(xargs <<<"$todo")" >&2; exit 1; };;
off)
  todo="$(awk '$2 == "on" {print $1}' <<<"$st")"
  [[ -z "$todo" ]] && { echo "quarantine $DEV ($IP): off (no change)"; exit 0; }
  parallel q_off $todo >/dev/null && echo "quarantine $DEV ($IP): off (changed: $(xargs <<<"$todo"))" \
    || { echo "quarantine $DEV: ERROR on $(xargs <<<"$todo")" >&2; exit 1; };;
esac
