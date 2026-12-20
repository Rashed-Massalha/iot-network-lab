#!/usr/bin/env bash
# Shared helpers for the security toggles. Source it, don't run it.
#
# Every measure is one script, security/<measure>.sh on|off|status:
#   on / off   idempotent: only nodes that are not in the wanted state are changed
#   status     reads the real state from the nodes: on, off, or "partial"
# Exit code 0 = the command worked. The last line is always "<measure>: <state> ...".
set -uo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/lib.sh"
cd "$PROJECT_DIR"

RULES=configs/security
STATE_CONF=security/state.conf
SITE_ROUTERS="r-home r-factory r-farm"
FW_ROUTERS="$SITE_ROUTERS r-cloud"                    # stateful firewalls only here
ALL_ROUTERS="$SITE_ROUTERS r-isp1 r-isp2 r-cloud"
SWITCHES="sw-home sw-factory sw-farm"
# Order matters a little: logging first, so that the rules after it are logged at once.
MEASURES="drop-logging vlan-acl site-isolation dead-vlan mac-allowlist ospf-passive ospf-auth cloud-firewall rate-limit"
LOG_FLAG=/run/iot-drop-logging

c() { echo "clab-iot-$1"; }
on_node() { local n=$1; shift; docker exec "$(c "$n")" "$@"; }
sh_node() { docker exec "$(c "$1")" sh -c "$2"; }
vlan_ifs() { case $1 in r-factory) echo "eth3.10 eth3.20 eth3.30";; r-home|r-farm) echo "eth2.10 eth2.20 eth2.30";; esac; }

# parallel FUNCTION NODE... -> runs "FUNCTION NODE" for all nodes at once, prints the output
# in node order; fails if one of them failed.
parallel() {
  local fn=$1 n rc=0 dir; shift
  dir="$(mktemp -d)"
  for n in "$@"; do ( "$fn" "$n" > "$dir/$n" 2>&1; echo $? > "$dir/$n.rc" ) & done
  wait
  for n in "$@"; do cat "$dir/$n"; [[ "$(cat "$dir/$n.rc")" == 0 ]] || rc=1; done
  rm -rf "$dir"; return $rc
}

need_lab() {
  local n; for n in "$@"; do
    [[ "$(docker inspect -f '{{.State.Running}}' "$(c "$n")" 2>/dev/null)" == true ]] \
      || { echo "ERROR: $(c "$n") is not running (deploy the lab first)" >&2; exit 1; }
  done
}

# Already-open connections are checked again: without this an accepted connection would
# stay accepted ("ct state established") after the rule against it is switched on.
flush_conntrack() { on_node "$1" conntrack -F >/dev/null 2>&1; }

logging_on() { sh_node "$1" "test -e $LOG_FLAG" 2>/dev/null; }

# fill_logs NODE: puts the log rule into every empty log_<rule> chain of the iot_* tables.
# Prefix: "<router> <measure>/<rule>: ". At most 10 lines/s per rule (burst 20).
fill_logs() {
  local n=$1 rules
  rules="$(on_node "$n" nft -s list ruleset inet | awk -v r="$n" '
    $1 == "table" {t = $3}
    $1 == "chain" && $2 ~ /^log_/ {ch = $2; empty = 1; next}
    ch && $1 == "limit" {empty = 0}
    ch && $1 == "}" {
      if (empty) { m = t; sub(/^iot_/, "", m); gsub(/_/, "-", m); k = ch; sub(/^log_/, "", k)
        printf "add rule inet %s %s limit rate 10/second burst 20 packets log prefix \"%s %s/%s: \" group 5\n", t, ch, r, m, k }
      ch = "" }')"
  [[ -z "$rules" ]] || docker exec -i "$(c "$n")" nft -f - <<<"$rules"
}

# nft_toggle MEASURE FAMILY "NODES" on|off|status
#   table name iot_<measure>; rules from configs/security/<measure>.nft with the node's
#   names (configs/security/sites/<node>.nft) in front, or <measure>/<node>.nft.
#   Optional functions after_on NODE / after_off NODE do extra work.
nft_toggle() {
  MEASURE=$1 FAMILY=$2; local nodes=$3 cmd=${4:-}
  TABLE="iot_${MEASURE//-/_}"
  case "$cmd" in on|off|status) ;; *) echo "usage: security/$MEASURE.sh on|off|status" >&2; exit 2;; esac
  need_lab $nodes
  run_toggle "$cmd" nft_is_on nft_on nft_off $nodes
}
nft_is_on() { on_node "$1" nft list table "$FAMILY" "$TABLE" >/dev/null 2>&1; }
nft_on() {
  local n=$1
  if [[ -f "$RULES/$MEASURE/$n.nft" ]]; then cat "$RULES/$MEASURE/$n.nft"
  else cat "$RULES/sites/$n.nft" "$RULES/$MEASURE.nft"; fi | docker exec -i "$(c "$n")" nft -f - || return 1
  declare -F after_on >/dev/null && { after_on "$n" || return 1; }
  if [[ $FAMILY == inet ]]; then
    if logging_on "$n"; then fill_logs "$n" || return 1; fi
    flush_conntrack "$n"
  fi
}
nft_off() {
  on_node "$1" nft delete table "$FAMILY" "$TABLE" || return 1
  declare -F after_off >/dev/null && { after_off "$1" || return 1; }
  [[ $FAMILY != inet ]] || flush_conntrack "$1"
}

# run_toggle on|off|status IS_ON_FN ON_FN OFF_FN NODE...   (uses $MEASURE)
run_toggle() {
  local cmd=$1 is_on=$2 do_on=$3 do_off=$4; shift 4
  _is_on=$is_on
  local st; st="$(parallel _state "$@")"
  local n_on n_all; n_on="$(grep -c ' on$' <<<"$st")"; n_all=$#
  if [[ $cmd == status ]]; then
    if [[ $n_on == "$n_all" ]]; then echo "$MEASURE: on"
    elif [[ $n_on == 0 ]]; then echo "$MEASURE: off"
    else echo "$MEASURE: partial ($(xargs <<<"$st"))"; fi
    return 0
  fi
  local todo want fn
  if [[ $cmd == on ]]; then want=on; fn=$do_on; todo="$(awk '$2 == "off" {print $1}' <<<"$st")"
  else want=off; fn=$do_off; todo="$(awk '$2 == "on" {print $1}' <<<"$st")"; fi
  if [[ -z "$todo" ]]; then echo "$MEASURE: $want (no change)"; return 0; fi
  if parallel "$fn" $todo; then echo "$MEASURE: $want (changed: $(xargs <<<"$todo"))"
  else echo "$MEASURE: ERROR while switching $want on: $(xargs <<<"$todo")" >&2; return 1; fi
}
_state() { if "$_is_on" "$1"; then echo "$1 on"; else echo "$1 off"; fi; }

# state.conf: "<measure> on|off" per line
wanted() { awk -v m="$1" '$1 == m {print $2}' "$STATE_CONF"; }
