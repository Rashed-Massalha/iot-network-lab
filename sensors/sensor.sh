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
# reconnect goes through the random 2-5 s delay of the outer loop.
#
# Timestamps and backlog: every message carries the time it was MEASURED,
#     {"ts": <ms since 1970>, "values": {...}}
# so a reading that arrives late is stored at the right time. Each reading is also kept in
# a backlog file; a new mosquitto_pub first resends the backlog. Resending is harmless:
# ThingsBoard keeps one value per key and timestamp, so a duplicate overwrites itself.
# The backlog is cut to its last 12 readings once the connection has been healthy for
# 60 s, then every 30 s (same TCP connection, nothing unacknowledged in its send queue); it holds at most
# 720 readings (1 hour at 5 s). Readings continue on schedule while disconnected.
# Pacing (Phase 7, ThingsBoard rate limits): the backlog is resent only once the connection
# is up, newest reading first, at most REPLAY_RATE (5) readings per second, next to the live
# readings. ThingsBoard keeps the newest value as "latest", so the order does not matter for
# the stored data. Readings taken while still connecting go into the backlog, not straight
# to mosquitto_pub (they would arrive in one burst when the connection comes up).
#
# Environment (set in lab/iot.clab.yml; nothing secret there):
#   DEVICE_NAME     ThingsBoard device name (= node name), e.g. home-temperature
#   SENSOR_TYPE     generator in /sensors/types/<type>.awk, e.g. temperature
#   INTERVAL        whole seconds between readings (default 5)
#   MQTT_HOST       broker (default 10.100.0.10)     MQTT_PORT  (default 1883)
#   MQTT_KEEPALIVE  MQTT keepalive in seconds (default 30)
#   TOKEN_FILE      access token file (default /run/secrets/token, bind-mounted from
#                   sensors/tokens/<device>.token, git-ignored)
#   MODE_FILE       transport mode, read before EVERY connect (Phase 6; default
#                   /sensors/mode/transport, bind-mounted from sensors/mode/, written by
#                   security/mqtt-tls.sh and security/x509.sh; missing file = plain):
#                     plain  port 1883, access token
#                     tls    port 8883, server certificate checked against the lab CA, token
#                     x509   port 8883, lab CA + the sensor's own client certificate, no token
#   PKI_DIR         ca.crt, client.crt, client.key (default /run/secrets/pki, bind-mounted from
#                   pki/sensors/<device>/, git-ignored)
#   The host name is checked against the server certificate (SAN IP 10.100.0.10): no --insecure.
#
# The token and TLS options go into a mosquitto_pub config file (/tmp/mqtt/mosquitto_pub,
# mode 600) instead of the command line, so the token never shows up in `ps` (on the host,
# `ps` lists every container process with its arguments).
#
# Demo hooks (docker exec clab-iot-<device> ...):
#   /tmp/inject.json  the next reading is this file's content (e.g. {"temperature": 35}),
#                     then the file is deleted            (anomaly demos, Phase 7)
#   /tmp/pause        nothing is sent while it exists; the connection stays open
#                                                          (inactivity tests)
# Log lines (docker logs) are timestamped. The failover tests count
#   "connect attempt"       a new mosquitto_pub process (outer loop)
#   "MQTT connection up"    a new TCP connection to the broker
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
MODE_FILE="${MODE_FILE:-/sensors/mode/transport}"
PKI_DIR="${PKI_DIR:-/run/secrets/pki}"
MODE=plain
STATE=/tmp/sensor.state
CFG_DIR=/tmp/mqtt
PIDFILE=/tmp/mqtt/pub.pid
BACKLOG=/tmp/sensor.backlog                   # readings not yet known to be stored
NEXTFILE=/tmp/sensor.next                     # uptime (s) at which the next reading is due
KEEP=12                                       # readings kept when the backlog is trimmed
MAXLOG=720                                    # upper limit of the backlog
REPLAYF=/tmp/sensor.replay                    # backlog copy being resent (newest first)
REPLAY_RATE="${REPLAY_RATE:-5}"               # backlog readings resent per second (Phase 7)

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $DEVICE: $*" >&3; }
seed() { od -An -N4 -tu4 /dev/urandom | tr -d ' '; }

# ---- mosquitto_pub options from a private config file ($XDG_CONFIG_HOME/mosquitto_pub) ----
# Sets MODE and MQTT_PORT from the mode file and writes the options for this connect.
write_config() {
  local token=""
  MODE=plain; [ -r "$MODE_FILE" ] && read -r MODE < "$MODE_FILE"
  case "$MODE" in
    plain) MQTT_PORT=1883 ;;
    tls|x509) MQTT_PORT=8883
      for f in ca.crt client.crt client.key; do [ -r "$PKI_DIR/$f" ] || { WHY="$PKI_DIR/$f missing (run scripts/pki/pki.sh)"; return 1; }; done ;;
    *) WHY="unknown mode '$MODE' in $MODE_FILE"; return 1 ;;
  esac
  [ -r "$TOKEN_FILE" ] && token="$(tr -d ' \r\n' < "$TOKEN_FILE")"
  if [ -z "$token" ] && [ "$MODE" != x509 ]; then
    WHY="no token in $TOKEN_FILE (run scripts/provision_tb.sh)"; return 1
  fi
  mkdir -p "$CFG_DIR"; chmod 700 "$CFG_DIR"
  ( umask 077
    { [ "$MODE" != x509 ]          && echo "-u $token"
      [ "$MODE" != plain ]         && echo "--cafile $PKI_DIR/ca.crt"
      [ "$MODE" = x509 ]           && echo "--cert $PKI_DIR/client.crt" && echo "--key $PKI_DIR/client.key"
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
#      own mosquitto_pub in this container). Sets SENDQ = bytes not yet acknowledged. ----
CONN=""; SENDQ=0; REPLAY=0; RPOS=1; RLEFT=0
conn_watch() {
  local cur out
  out="$(netstat -tn 2>/dev/null | awk -v p=":$MQTT_PORT\$" -v c="$CONN" '
           $6 == "ESTABLISHED" && $5 ~ p { if ($4 == c) { keep = 1; kq = $3 }
                                           if (first == "") { first = $4; fq = $3 } }
           END { if (keep) print c, kq; else if (first != "") print first, fq }')"
  cur="${out%% *}"; SENDQ="${out##* }"
  [ "$cur" = "$CONN" ] && return 0
  if [ -n "$cur" ]; then
    # copy of the backlog, newest first, resent at REPLAY_RATE per second by generate()
    REPLAY=0; RPOS=1; RLEFT=0
    if [ -s "$BACKLOG" ]; then
      tac "$BACKLOG" > "$REPLAYF" 2>/dev/null || sed '1!G;h;$!d' "$BACKLOG" > "$REPLAYF"
      REPLAY="$(wc -l < "$REPLAYF")"; RLEFT=$REPLAY
    fi
    log "MQTT connection up: $cur -> $MQTT_HOST:$MQTT_PORT (backlog resent: $REPLAY readings, at most $REPLAY_RATE per second)"
  else
    log "MQTT connection lost; stopping mosquitto_pub (restart loop reconnects after a random delay)"
    kill "$(pub_pid)" 2>/dev/null
  fi
  CONN="$cur"; HEALTHY=0
}

# ---- schedule: one reading every INTERVAL s, also while disconnected (no drift) ----
due() {  # true when a reading is due; then plans the next one
  local up next=0
  read -r up _ < /proc/uptime; up="${up%.*}"
  [ -r "$NEXTFILE" ] && read -r next < "$NEXTFILE"
  [ "$up" -ge "$next" ] || return 1
  next=$((next + INTERVAL)); [ "$next" -gt "$up" ] || next=$((up + INTERVAL))
  echo "$next" > "$NEXTFILE"
}

# ---- take one reading: MSG = {"ts":...,"values":{...}}, also appended to the backlog ----
MSG=""
take_reading() {
  local now out values
  MSG=""
  [ -f /tmp/pause ] && return 1
  now="$(date +%s)"
  if [ -f /tmp/inject.json ]; then
    values="$(tr -d '\r\n' < /tmp/inject.json)"; rm -f /tmp/inject.json
    log "inject: sending /tmp/inject.json once: $values"
  else
    out="$(awk -v seed="$(seed)" -v state="$(cat "$STATE" 2>/dev/null)" -v dev="$DEVICE" \
             -v dt="$INTERVAL" -v now="$now" -v ranges="$DIR/ranges.conf" \
             -f "$DIR/lib.awk" -f "$DIR/types/$TYPE.awk")" \
      || { log "generator error (type $TYPE)"; return 1; }
    printf '%s' "${out%%|*}" > "$STATE"
    values="${out#*|}"
  fi
  MSG="{\"ts\":${now}000,\"values\":$values}"
  echo "$MSG" >> "$BACKLOG"
}

trim_backlog() {  # N: keep the last N readings
  [ -f "$BACKLOG" ] || return 0
  tail -n "$1" "$BACKLOG" > "$BACKLOG.new" && mv "$BACKLOG.new" "$BACKLOG"
}

# ---- everything mosquitto_pub sends: first the backlog, then one reading per INTERVAL ----
generate() {
  HEALTHY=0
  trim_backlog "$MAXLOG"
  CONN=""; RLEFT=0
  while :; do
    pub_gone && exit 0
    if [ "$RLEFT" -gt 0 ] && [ -n "$CONN" ]; then   # paced backlog resend
      n=$REPLAY_RATE; [ "$n" -gt "$RLEFT" ] && n=$RLEFT
      sed -n "${RPOS},$((RPOS + n - 1))p" "$REPLAYF"
      RPOS=$((RPOS + n)); RLEFT=$((RLEFT - n))
    fi
    if due; then
      conn_watch
      # healthy = connected, nothing unacknowledged, backlog fully resent (only then trimmed)
      if [ -n "$CONN" ] && [ "$SENDQ" = 0 ] && [ "$RLEFT" = 0 ]; then HEALTHY=$((HEALTHY + INTERVAL)); else HEALTHY=0; fi
      if [ "$HEALTHY" -ge 60 ]; then trim_backlog "$KEEP"; HEALTHY=30; fi
      # live reading: straight to mosquitto_pub once connected, otherwise only into the backlog
      take_reading && [ -n "$CONN" ] && printf '%s\n' "$MSG"     # dies here (SIGPIPE) if mosquitto_pub has gone
    elif [ -z "$CONN" ]; then
      conn_watch                               # still connecting: look every second
    fi
    sleep 1
  done
}

log "start: type=$TYPE interval=${INTERVAL}s broker=$MQTT_HOST keepalive=${KEEPALIVE}s qos=1 mode file=$MODE_FILE"
rm -f "$NEXTFILE"                              # uptime restarts after a reboot
attempt=0
while :; do
  if ! write_config; then
    log "cannot connect: $WHY; retry in 10s"
    sleep 10; continue
  fi
  attempt=$((attempt + 1))
  log "connect attempt $attempt to $MQTT_HOST:$MQTT_PORT (mode $MODE)"
  rm -f "$PIDFILE"
  # the small sh records its PID, then becomes mosquitto_pub (exec keeps the PID)
  generate | sh -c 'echo $$ > "$0"; exec mosquitto_pub "$@"' "$PIDFILE" \
               -l -h "$MQTT_HOST" -p "$MQTT_PORT" -i "$DEVICE" \
               -t v1/devices/me/telemetry -k "$KEEPALIVE" -q 1
  rc=$?
  delay="$(awk -v s="$(seed)" 'BEGIN { srand(s); printf "%.1f", 2 + rand() * 3 }')"
  log "mosquitto_pub exited with code $rc; retry in ${delay}s"
  # wait, but keep measuring on schedule (the reading goes into the backlog)
  i=0
  while [ "$i" -lt "${delay%.*}" ]; do due && take_reading; sleep 1; i=$((i + 1)); done
  sleep "0.${delay#*.}"
done
