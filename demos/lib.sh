#!/usr/bin/env bash
# Shared helpers for the security demos. Source it, don't run it.
# Options of every demo: --quiet (no narration, only PASS/FAIL and evidence).
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/security/lib.sh"
. "$PROJECT_DIR/tests/lib.sh"
load_env
Q="python3 tests/tb_query.py"
ATTACKER=$ATTACKER_IMG
TB_IP=10.100.0.10
QUIET=0; [[ "${1:-}" == --quiet ]] && QUIET=1
mapfile -t DEVS < <(awk '!/^[[:space:]]*#/ && NF {print $1}' sensors/devices.conf)
DEMO="$(basename "$0" .sh)"
DEMO_START="$(date +%s%3N)"

ms() { date +%s%3N; }
say() { [[ $QUIET == 1 ]] || printf '\n\033[1m>> %s\033[0m\n' "$*"; }    # narration
show() { sed 's/^/     | /'; }                                          # evidence
title() { echo; echo "=== Demo $DEMO: $* ==="; }

# attack NODE COMMAND...: runs the attacker toolbox inside NODE's network, so the packets
# come from that node's own address. At most 60 s.
attack() { local n=$1; shift; timeout 60 docker run --rm --network "container:$(c "$n")" "$ATTACKER" "$@"; }

# need measure=on|off ...: puts the listed measures into the state this step needs
need() {
  local x out
  for x in "$@"; do
    out="$("security/${x%=*}.sh" "${x#*=}" 2>&1)" || { echo "     | $out"; fail "cannot set $x"; }
    [[ "$out" == *"no change"* ]] || echo "     | $out"
  done
}

# capture NODE IF FILTER -> starts tcpdump; cap_end prints what it saw
capture() { docker rm -f demo-cap >/dev/null 2>&1
  docker run -d --name demo-cap --network "container:$(c "$1")" "$ATTACKER" tcpdump -i "$2" -nn -l "$3" >/dev/null
  local i; for i in $(seq 20); do docker logs demo-cap 2>&1 | grep -q "listening on" && return; sleep 0.2; done; }
cap_end() { docker stop -t 1 demo-cap >/dev/null 2>&1; docker logs demo-cap 2>/dev/null; docker rm -f demo-cap >/dev/null 2>&1; }

# echo server on NODE port 2222 (a target that certainly answers while nothing blocks it)
listener() { docker rm -f demo-listener >/dev/null 2>&1
  docker run -d --name demo-listener --network "container:$(c "$1")" "$ATTACKER" nc -lk -p 2222 -e cat >/dev/null; sleep 0.5; }
# ping / TCP probes from NODE; the exit code says if the target answered
ping_from() { attack "$1" ping -c 3 -i 0.3 -W 1 "$2" | grep -E 'packets transmitted' | show; [[ ${PIPESTATUS[0]} == 0 ]]; }
tcp_from()  { local o; o="$(attack "$1" sh -c "echo 'hello from $1' | nc -w 2 $2 $3" 2>&1)"; echo "${o:-(no answer within 2 s)}" | show; [[ "$o" == "hello from $1" ]]; }
opens()     { attack "$1" nc -z -w 2 "$2" "$3" >/dev/null 2>&1; }       # TCP port opens?

# sensors_ok [SECONDS]: all 18 sensors active with a reading newer than 15 s (waits if needed)
sensors_ok() {
  local i max=${1:-20} out
  for ((i=0; i<=max; i+=3)); do out="$($Q fresh 15 2>&1)" && { pass "the 18 sensors still deliver data (every key newer than 15 s)"; return; }; sleep 3; done
  fail "sensors not delivering: $(grep BAD <<<"$out" | head -4 | xargs)"
}
# max_gap START END DEV... -> largest gap (s) in the stored data
max_gap() { $Q gaps "$@" | awk '{split($2,a,"="); if (a[2]+0 > m) m = a[2]+0} END {printf "%.1f", m}'; }

cleanup_demo() { :; }       # a demo may replace this
finish() {
  local rc=$?
  trap - EXIT INT TERM
  cleanup_demo
  docker rm -f demo-cap demo-listener demo-pcap >/dev/null 2>&1
  say "Back to the wanted state (security/state.conf)"
  security/apply-state.sh > /tmp/demo-restore.$$ 2>&1 || { fail "restore failed"; cat /tmp/demo-restore.$$; }
  grep -v "no change" /tmp/demo-restore.$$ | show; rm -f /tmp/demo-restore.$$
  summary "Demo $DEMO" || rc=1
  exit $rc
}
trap finish EXIT
trap 'exit 130' INT TERM
