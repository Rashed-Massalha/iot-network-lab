#!/bin/sh
# Sensor telemetry loop (Phase 4). Runs in every sensor container (eclipse-mosquitto:2,
# BusyBox sh/awk; no bash), started by configs/sensors/sensor-init.sh after eth1 is up.
#
# Design (security plan): ONE persistent MQTT connection per sensor,
#     generator | mosquitto_pub -l ... -k 30 -q 1
# inside an outer restart loop with a random 2-5 s delay before each reconnect. When
# mosquitto_pub exits, the generator dies on its next write (SIGPIPE) and the loop
# reconnects. mosquitto_pub exits by itself only when it cannot connect at all. Once
# connected, libmosquitto would re-establish a LOST connection on its own, about 1 s
# after the broker is reachable again, without the random delay, so all sensors would
# reconnect in lock-step (Phase 4 finding, F4). Therefore the generator watches the TCP
# connection: when an established connection is gone, it stops mosquitto_pub, and every
# reconnect goes through the random 2-5 s delay of the outer loop. Queued QoS 1 messages of
# the dead connection are dropped with it (with server-side timestamps they would mostly
# be overwritten anyway, see docs/problems.md).
#
# Environment (set in lab/iot.clab.yml; nothing secret there):
#   DEVICE_NAME     ThingsBoard device name (= node name), e.g. home-temperature
#   SENSOR_TYPE     generator in /sensors/types/<type>.awk, e.g. temperature
#   INTERVAL        whole seconds between readings (default 5)
#   MQTT_HOST       broker (default 10.100.0.10)     MQTT_PORT  (default 1883)
#   MQTT_KEEPALIVE  MQTT keepalive in seconds (default 30)
#   TOKEN_FILE      access token file (default /run/secrets/token, bind-mounted from
#                   sensors/tokens/<device>.token, git-ignored)
#   TLS (Phase 6; unset now): MQTT_CAFILE, and for X.509 client auth MQTT_CERT + MQTT_KEY.
#                   Set MQTT_PORT=8883 with them. With MQTT_CERT set the token is optional.
#
# The token and TLS options go into a mosquitto_pub config file (/tmp/mqtt/mosquitto_pub,
# mode 600) instead of the command line, so the token never shows up in `ps` (on the host,
# `ps` lists every container process with its arguments).
#
# Demo hooks (docker exec clab-iot-<device> ...):
#   /tmp/inject.json  the next message sends this file's content instead of a reading,
#                     then the file is deleted            (anomaly demos, Phase 7)
#   /tmp/pause        nothing is sent while it exists; the connection stays open
#                                                          (inactivity tests)
# Log lines (docker logs) are timestamped. The failover tests count
#   "connect attempt"       a new mosquitto_pub process (outer loop)
#   "MQTT connection up"    a new TCP connection to the broker (checked once per reading)
#   "MQTT connection lost"  the established connection is gone; mosquitto_pub is stopped
set -u
exec 3>&1                                     # fd 3 = container log, also inside the pipe

DIR="${SENSORS_DIR:-/sensors}"
DEVICE="${DEVICE_NAME:?DEVICE_NAME not set}"
TYPE="${SENSOR_TYPE:?SENSOR_TYPE not set}"
INTERVAL="${INTERVAL:-5}"
MQTT_HOST="${MQTT_HOST:-10.100.0.10}"
MQTT_PORT="${MQTT_PORT:-1883}"
KEEPALIVE="${MQTT_KEEPALIVE:-30}"
TOKEN_FILE="${TOKEN_FILE:-/run/secrets/token}"
STATE=/tmp/sensor.state
CFG_DIR=/tmp/mqtt
PIDFILE=/tmp/mqtt/pub.pid

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $DEVICE: $*" >&3; }
seed() { od -An -N4 -tu4 /dev/urandom | tr -d ' '; }

# ---- mosquitto_pub options from a private config file ($XDG_CONFIG_HOME/mosquitto_pub) ----
write_config() {
  local token=""
  [ -r "$TOKEN_FILE" ] && token="$(tr -d ' \r\n' < "$TOKEN_FILE")"
  if [ -z "$token" ] && [ -z "${MQTT_CERT:-}" ]; then
    return 1
  fi
  mkdir -p "$CFG_DIR"; chmod 700 "$CFG_DIR"
  ( umask 077
    { [ -n "$token" ]              && echo "-u $token"
      [ -n "${MQTT_CAFILE:-}" ]    && echo "--cafile $MQTT_CAFILE"
      [ -n "${MQTT_CERT:-}" ]      && echo "--cert $MQTT_CERT"
      [ -n "${MQTT_KEY:-}" ]       && echo "--key $MQTT_KEY"
      true
    } > "$CFG_DIR/mosquitto_pub" )
  export XDG_CONFIG_HOME="$CFG_DIR"
}

# ---- this attempt's mosquitto_pub: alive? (shell builtins only, no extra process) ----
pub_pid() { local p=""; [ -r "$PIDFILE" ] && read -r p < "$PIDFILE"; echo "$p"; }
pub_gone() {  # true once mosquitto_pub has exited (unknown PID = still starting)
  local p; p="$(pub_pid)"
  [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null
}

# ---- log a new broker connection; stop mosquitto_pub when the connection is lost.
#      Keeps the current connection if a second, short-lived one exists (e.g. a test's
#      own mosquitto_pub in this container). ----
CONN=""
conn_watch() {
  local cur
  cur="$(netstat -tn 2>/dev/null | awk -v p=":$MQTT_PORT\$" -v c="$CONN" '
           $6 == "ESTABLISHED" && $5 ~ p { if ($4 == c) keep = 1; if (first == "") first = $4 }
           END { print (keep ? c : first) }')"
  [ "$cur" = "$CONN" ] && return 0
  if [ -n "$cur" ]; then
    log "MQTT connection up: $cur -> $MQTT_HOST:$MQTT_PORT"
  else
    log "MQTT connection lost; stopping mosquitto_pub (restart loop reconnects after a random delay)"
    kill "$(pub_pid)" 2>/dev/null
  fi
  CONN="$cur"
}

# ---- sleep N whole seconds; leave the generator early once mosquitto_pub has exited ----
wait_s() {
  local i=0
  while [ "$i" -lt "$1" ]; do
    sleep 1; i=$((i + 1))
    pub_gone && exit 0
  done
}

# ---- one reading per INTERVAL to stdout (the pipe into mosquitto_pub) ----
generate() {
  local out msg
  while :; do
    conn_watch
    if [ -f /tmp/pause ]; then wait_s 1; continue; fi
    if [ -f /tmp/inject.json ]; then
      msg="$(tr -d '\r\n' < /tmp/inject.json)"; rm -f /tmp/inject.json
      log "inject: sending /tmp/inject.json once: $msg"
    else
      out="$(awk -v seed="$(seed)" -v state="$(cat "$STATE" 2>/dev/null)" -v dev="$DEVICE" \
               -v dt="$INTERVAL" -v now="$(date +%s)" -v ranges="$DIR/ranges.conf" \
               -f "$DIR/lib.awk" -f "$DIR/types/$TYPE.awk")" \
        || { log "generator error (type $TYPE)"; wait_s "$INTERVAL"; continue; }
      printf '%s' "${out%%|*}" > "$STATE"
      msg="${out#*|}"
    fi
    printf '%s\n' "$msg"                       # dies here (SIGPIPE) once mosquitto_pub has gone
    wait_s "$INTERVAL"
  done
}

tls=off; [ -n "${MQTT_CAFILE:-}" ] && tls=on
log "start: type=$TYPE interval=${INTERVAL}s broker=$MQTT_HOST:$MQTT_PORT keepalive=${KEEPALIVE}s qos=1 tls=$tls"
attempt=0
while :; do
  if ! write_config; then
    log "no token in $TOKEN_FILE (run scripts/provision_tb.sh); retry in 10s"
    sleep 10; continue
  fi
  attempt=$((attempt + 1))
  log "connect attempt $attempt to $MQTT_HOST:$MQTT_PORT"
  rm -f "$PIDFILE"
  # the small sh records its PID, then becomes mosquitto_pub (exec keeps the PID)
  generate | sh -c 'echo $$ > "$0"; exec mosquitto_pub "$@"' "$PIDFILE" \
               -l -h "$MQTT_HOST" -p "$MQTT_PORT" -i "$DEVICE" \
               -t v1/devices/me/telemetry -k "$KEEPALIVE" -q 1
  rc=$?
  delay="$(awk -v s="$(seed)" 'BEGIN { srand(s); printf "%.1f", 2 + rand() * 3 }')"
  log "mosquitto_pub exited with code $rc; retry in ${delay}s"
  sleep "$delay"
done
