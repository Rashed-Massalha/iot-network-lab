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
# Wanted state. IOT_STATE_CONF may point to another file (tests/phase5.sh: Phase 6 lines off).
# Never use "cmd | grep -q" on docker exec output here: with pipefail, grep -q quitting early
# can make the pipeline fail (SIGPIPE) -> use "grep -c ... >/dev/null" (Phase 6 finding).
STATE_CONF="${IOT_STATE_CONF:-security/state.conf}"
SITE_ROUTERS="r-home r-factory r-farm"
FW_ROUTERS="$SITE_ROUTERS r-cloud"                    # stateful firewalls only here
ALL_ROUTERS="$SITE_ROUTERS r-isp1 r-isp2 r-cloud"
SWITCHES="sw-home sw-factory sw-farm"
# Order matters a little: logging first, so that the rules after it are logged at once;
# mqtt-tls before x509 (x509 needs TLS; mqtt-tls off switches x509 off first by itself).
NET_MEASURES="drop-logging vlan-acl site-isolation dead-vlan mac-allowlist ospf-passive ospf-auth cloud-firewall rate-limit"
ENC_MEASURES="mqtt-tls x509 wireguard"                 # Phase 6: encryption
# Phase 7: application layer (port-isolation is a switch setting, but it came with Phase 7)
APP_MEASURES="port-isolation tb-customers tb-rate-limits tb-alarms login-lockout"
MEASURES="$NET_MEASURES $ENC_MEASURES $APP_MEASURES"
LOG_FLAG=/run/iot-drop-logging
mapfile -t SENSORS < <(awk '!/^[[:space:]]*#/ && NF {print $1}' sensors/devices.conf)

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

# ---- Phase 6: sensor transport mode -------------------------------------------------
# sensors/mode/transport (bind-mounted into every sensor at /sensors/mode/transport) holds
# plain, tls or x509. Sensors read it before every connect. Missing file = plain.
MODE_FILE=sensors/mode/transport
mode_now()  { local m=""; [[ -r $MODE_FILE ]] && read -r m < "$MODE_FILE"; echo "${m:-plain}"; }
mqtt_port() { case "$(mode_now)" in tls|x509) echo 8883;; *) echo 1883;; esac; }
set_mode()  { mkdir -p "${MODE_FILE%/*}"; printf '%s\n' "$1" > "$MODE_FILE.new" && mv "$MODE_FILE.new" "$MODE_FILE"; }

# Reconnect every sensor once, through its own restart loop (random 2-5 s delay):
#   snapshot_pubs        remember each sensor's current mosquitto_pub PID
#   ... change the mode file / ThingsBoard credentials ...
#   restart_pubs         stop each remembered mosquitto_pub that is still running. A sensor
#                        that has already reconnected by itself is left alone (one reconnect).
pub_pid_of() { docker exec "$(c "$1")" sh -c 'cat /tmp/mqtt/pub.pid 2>/dev/null' 2>/dev/null; }
_snap_one()  { pub_pid_of "$1" > "$SNAP_DIR/$1"; }
snapshot_pubs() { SNAP_DIR="$(mktemp -d)"; parallel _snap_one "${SENSORS[@]}" >/dev/null; }
_restart_one() {
  local old; old="$(cat "$SNAP_DIR/$1" 2>/dev/null)"; [[ -n "$old" ]] || return 0
  docker exec "$(c "$1")" sh -c "[ \"\$(cat /tmp/mqtt/pub.pid 2>/dev/null)\" = '$old' ] && kill $old" >/dev/null 2>&1; return 0
}
restart_pubs() { parallel _restart_one "${SENSORS[@]}" >/dev/null; rm -rf "$SNAP_DIR"; }

# ThingsBoard REST for the toggles (needs load_env): tb_api METHOD PATH [JSON body on stdin]
tb_api() {
  [[ -n "${TB_JWT:-}" ]] || TB_JWT="$(tb_login)" || return 1
  if [[ $1 == GET ]]; then curl -fsS "$TB_URL$2" -H "X-Authorization: Bearer $TB_JWT"
  else curl -fsS -X "$1" "$TB_URL$2" -H "X-Authorization: Bearer $TB_JWT" -H 'Content-Type: application/json' -d @-; fi
}
tb_device_id() { tb_api GET "/api/tenant/devices?deviceName=$1" | jq -er .id.id; }

# ---- Phase 6: helpers for demos and tests --------------------------------------------
ATTACKER_IMG=iot-lab/attacker:1.1

# mqtt_try NODE PORT AUTH [CLIENT_ID] [TOPIC] [MESSAGE]
#   One MQTT publish (QoS 1) to ThingsBoard from NODE's network (attacker image), as an attacker
#   or a test would do it. Exit 0 = connection accepted AND message acknowledged. Prints
#   mosquitto_pub's error message. The token never appears on a command line.
#   AUTH  token:FILE   access token read from FILE (on 8883 also checks the server certificate)
#         cert:DIR     client certificate DIR/client.crt + DIR/client.key, server check DIR/ca.crt
#         none:DIR     TLS with only DIR/ca.crt: no client certificate, no token
mqtt_try() {
  local node=$1 port=$2 auth=$3 id=${4:-probe-$RANDOM} topic=${5:-v1/devices/me/attributes} msg=${6:-'{"probe":1}'}
  local kind=${auth%%:*} arg=${auth#*:} opts="" mnt=()
  case $kind in
    token) opts="-u $(tr -d ' \r\n' < "$arg")"
           [[ $port == 8883 ]] && { mnt=(-v "$PROJECT_DIR/pki/public:/c:ro"); opts+=$'\n--cafile /c/ca.crt'; } ;;
    cert)  mnt=(-v "$(realpath "$arg"):/c:ro"); opts=$'--cafile /c/ca.crt\n--cert /c/client.crt\n--key /c/client.key' ;;
    none)  mnt=(-v "$(realpath "$arg"):/c:ro"); opts="--cafile /c/ca.crt" ;;
    *) echo "mqtt_try: unknown AUTH $auth" >&2; return 2 ;;
  esac
  printf '%s\n' "$opts" | timeout 40 docker run --rm -i --network "container:$(c "$node")" "${mnt[@]}" "$ATTACKER_IMG" sh -c \
    "umask 077; mkdir -p /tmp/o; cat > /tmp/o/mosquitto_pub; XDG_CONFIG_HOME=/tmp/o timeout 25 mosquitto_pub -h 10.100.0.10 -p $port -i '$id' -q 1 -t '$topic' -m '$msg' 2>&1"
}

# reconnect_sensor DEVICE: stop its mosquitto_pub now; it reconnects after its random delay
reconnect_sensor() { docker exec "$(c "$1")" sh -c 'p=$(cat /tmp/mqtt/pub.pid 2>/dev/null); [ -n "$p" ] && kill $p' >/dev/null 2>&1; }

# rotate_token DEVICE: new random access token in ThingsBoard and in sensors/tokens/<device>.token
# (written in place: the sensor's bind mount sees it), then the sensor reconnects. Needs
# load_env and ACCESS_TOKEN credentials (x509 off). The token is never printed.
rotate_token() {
  local d=$1 f="sensors/tokens/$1.token" id new
  id="$(tb_device_id "$d")" || return 1
  new="$(openssl rand -hex 10)"
  tb_api GET "/api/device/$id/credentials" | jq -e '.credentialsType == "ACCESS_TOKEN"' >/dev/null \
    || { echo "rotate_token: $d does not use an access token (x509 on?)" >&2; return 1; }
  tb_api GET "/api/device/$id/credentials" | NEW_TOKEN="$new" jq '.credentialsId = env.NEW_TOKEN' \
    | tb_api POST /api/device/credentials | jq -e '.credentialsType == "ACCESS_TOKEN"' >/dev/null || return 1
  ( umask 077; printf '%s\n' "$new" > "$f" ); unset new
  reconnect_sensor "$d"
}

# pcap_start NODE IF FILTER FILE / pcap_stop: tcpdump -w into FILE (demos/captures/ is
# git-ignored; files mode 600, because a capture of plain MQTT contains access tokens)
pcap_start() {
  docker rm -f demo-pcap >/dev/null 2>&1; mkdir -p "$(dirname "$4")"; chmod 700 "$(dirname "$4")"
  ( umask 077; exec timeout 120 docker run --rm --name demo-pcap --network "container:$(c "$1")" "$ATTACKER_IMG" \
      tcpdump -i "$2" -nn -U -w - "$3" > "$4" 2>/dev/null ) &
  PCAP_PID=$!; sleep 2
}
pcap_stop() { docker stop -t 2 demo-pcap >/dev/null 2>&1; wait "$PCAP_PID" 2>/dev/null; return 0; }

# ---- Phase 7 --------------------------------------------------------------------------
# state_with_off MEASURE... -> path of a temporary copy of the wanted state in which the named
# measures are "off". Tests of earlier phases export IOT_STATE_CONF=<that file>, so the
# demos' restore (apply-state.sh) does not switch later phases' measures on.
state_with_off() {
  local f; f="$(mktemp /tmp/iot-state.XXXXXX)"
  awk -v off="$*" 'BEGIN {n = split(off, o, " "); for (i = 1; i <= n; i++) x[o[i]] = 1}
       ($1 in x) {print $1, "off"; next} {print}' "$STATE_CONF" > "$f"
  echo "$f"
}

# ThingsBoard system administrator REST (tenant profile, security settings): tb_sys_api METHOD PATH
tb_sys_login() {
  JQ_P="$TB_SYSADMIN_PASSWORD" jq -n --arg u "${TB_SYSADMIN_USERNAME:-sysadmin@thingsboard.org}" '{username: $u, password: env.JQ_P}' \
    | curl -fsS -X POST "$TB_URL/api/auth/login" -H 'Content-Type: application/json' --data-binary @- | jq -er .token
}
tb_sys_api() {
  [[ -n "${TB_SYS_JWT:-}" ]] || TB_SYS_JWT="$(tb_sys_login)" || return 1
  if [[ $1 == GET ]]; then curl -fsS "$TB_URL$2" -H "X-Authorization: Bearer $TB_SYS_JWT"
  else curl -fsS -X "$1" "$TB_URL$2" -H "X-Authorization: Bearer $TB_SYS_JWT" -H 'Content-Type: application/json' -d @-; fi
}
# tb_code METHOD PATH [JWT] -> HTTP status only (body discarded), for checks of what is refused
tb_code() {
  curl -s -o /dev/null -w '%{http_code}' -X "$1" "$TB_URL$2" -H "X-Authorization: Bearer ${3:-$TB_JWT}"
}
# tb_user_login EMAIL PASSWORD_VARIABLE -> JWT (the password is read from the variable, never printed
# and never on a command line: jq builds the body, curl reads it from stdin)
tb_user_login() {
  JQ_P="${!2}" jq -n --arg u "$1" '{username: $u, password: env.JQ_P}' \
    | curl -fsS -X POST "$TB_URL/api/auth/login" -H 'Content-Type: application/json' --data-binary @- | jq -er .token
}
# env_new_password VAR: appends VAR=<random 24 letters/digits> to .env (mode 600) and reloads it
env_new_password() {
  ( umask 077; touch .env; [[ -s .env && "$(tail -c1 .env)" != "" ]] && echo >> .env
    printf '%s=%s\n' "$1" "$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 24)" >> .env )
  load_env
}
# Revoked devices (security/revoke.sh): one name per line in the git-ignored secrets/revoked.list.
# x509.sh leaves them alone, so apply-state.sh after a redeploy does not undo a revoke.
REVOKED_LIST="$PROJECT_DIR/secrets/revoked.list"
is_revoked() { [[ -r "$REVOKED_LIST" ]] && grep -qx -- "$1" "$REVOKED_LIST"; }
SITES="Home Factory Farm"
site_devices() { awk -v s="$1" '!/^[[:space:]]*#/ && $2 == s {print $1}' sensors/devices.conf; }
site_user() { echo "$(tr 'A-Z' 'a-z' <<<"$1")-user@lab.local"; }
site_pw_var() { echo "TB_$(tr 'a-z' 'A-Z' <<<"$1")_USER_PASSWORD"; }
