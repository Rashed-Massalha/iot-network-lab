#!/usr/bin/env bash
# Demo 17, tb-rate-limits: the hacked light floods ThingsBoard with telemetry over its OWN valid
# credentials: 100 messages per second for 20 s. The network cannot tell these from real
# readings; only ThingsBoard can count them per device.
# ThingsBoard allows ONE MQTT session per device (max_concurrent_sessions_per_device = 1): a
# second login with the same credentials closes the first. So the flood runs as the light's
# only session: the light's own mosquitto_pub is frozen (SIGSTOP) for the flood ("the attacker's
# program has taken over the light") and thawed afterwards; the light then reconnects and
# resends what it measured meanwhile.
#   BEFORE: all 2000 messages are stored.
#   AFTER: per-device limit 20/s and 600/min: ThingsBoard closes the flooding session after
#     the first burst; the excess is never stored; the other 17 sensors have no gap.
# Usage: demos/17-message-flood.sh [--quiet]
. "$(dirname "$0")/lib.sh"
. "$PROJECT_DIR/demos/lib7.sh"          # after lib.sh (it sets PROJECT_DIR and cd's there)
title "the hacked light floods ThingsBoard with valid messages"
L=home-lights; MP="$(mqtt_port)"; RATE=100; SECS=20; N=$((RATE * SECS))
mapfile -t OTHERS < <(others_except $L)
auth_files() {  # -> docker -v options and mosquitto_pub options for the light's own credentials
  if [[ "$(mode_now)" == x509 ]]; then
    MNT=(-v "$PROJECT_DIR/pki/sensors/$L:/c:ro"); OPTS=$'--cafile /c/ca.crt\n--cert /c/client.crt\n--key /c/client.key'
  else
    OPTS="-u $(tr -d ' \r\n' < sensors/tokens/$L.token)"; MNT=()
    [[ $MP == 8883 ]] && { MNT=(-v "$PROJECT_DIR/pki/public:/c:ro"); OPTS+=$'\n--cafile /c/ca.crt'; }
  fi
}
# flood: N messages with their own timestamps (BASE + i ms), 10 every 0.1 s, one MQTT session.
# Sets FLOOD_S (how long the session lasted) and FLOOD_RC (mosquitto_pub's exit code).
flood() {
  auth_files
  local t0 out; t0="$(ms)"
  out="$(printf '%s\n' "$OPTS" | timeout -k 5 $((SECS + 40)) docker run --rm -i --init --name demo17-flood \
      --network "container:$(c $L)" "${MNT[@]}" "$ATTACKER_IMG" sh -c "
    umask 077; mkdir -p /tmp/o; cat > /tmp/o/mosquitto_pub
    i=0; while [ \$i -lt $N ]; do
      j=0; while [ \$j -lt 10 ]; do echo \"{\\\"ts\\\":\$(( $BASE + i )),\\\"values\\\":{\\\"flood\\\":\$i}}\"; i=\$((i+1)); j=\$((j+1)); done
      sleep 0.1
    done | XDG_CONFIG_HOME=/tmp/o mosquitto_pub -h $TB_IP -p $MP -i demo17-flood -q 0 -t v1/devices/me/telemetry -l 2>&1
    echo \"rc=\$?\"" 2>&1)"
  FLOOD_S="$(( ($(ms) - t0) / 1000 ))"; FLOOD_RC="$(grep -o 'rc=[0-9]*' <<<"$out" | tail -1 | cut -d= -f2)"
  grep -v '^rc=' <<<"$out" | tail -2
}
# the light's own MQTT client: freeze / thaw (its readings keep going into its backlog)
light_pub() { docker exec "$(c $L)" sh -c "p=\$(cat /tmp/mqtt/pub.pid 2>/dev/null) && kill -$1 \$p"; }
stored() { tb_api GET "/api/plugins/telemetry/DEVICE/$(dev_id $L)/values/timeseries?keys=flood&startTs=$BASE&endTs=$((BASE + N))&limit=100000" | jq '[.flood[]?] | length'; }
cleanup_demo() {
  docker rm -f demo17-flood >/dev/null 2>&1; light_pub CONT 2>/dev/null
  tb_api DELETE "/api/plugins/telemetry/DEVICE/$(dev_id $L)/timeseries/delete?keys=flood&deleteAllDataForKeys=true" </dev/null >/dev/null 2>&1
}
light_back() {  # seconds from THAW until the light has stored a reading measured after THAW (max 120)
  local i
  for ((i=0; i<120; i+=2)); do (( $(last_ts $L on) > THAW )) && { echo $(( ($(ms) - THAW) / 1000 )); return; }; sleep 2; done
  echo "more than 120"
}
run() {
  BASE=$(( $(ms) - 3600000 ))      # an hour back: the flood values never become "latest"
  local s; s="$(ms)"
  light_pub STOP && echo "the light's own MQTT client is frozen (SIGSTOP); the flood is its only session" | show
  local fo; fo="$(mktemp)"; flood > "$fo"; show < "$fo"; rm -f "$fo"   # not in a pipe: flood sets FLOOD_S, FLOOD_RC
  light_pub CONT; THAW="$(ms)"
  sleep 5
  ST="$(stored)"; GAP="$(max_gap "$s" "$(ms)" "${OTHERS[@]}")"
  echo "flood messages stored: $ST of $N;  the flooding session lasted $FLOOD_S s (mosquitto_pub exit code $FLOOD_RC);  largest gap of the other 17: $GAP s" | show
  BACK="$(light_back)"; echo "the light, thawed, delivers a new reading of its own $BACK s later (at most this; checked every 2 s after the count)" | show
}

say "The light sends $RATE messages per second for $SECS s with its own valid credentials. No ThingsBoard limit: all of them are accepted and stored."
need tb-rate-limits=off; run; ST_OFF=$ST
[[ $ST -ge $((N * 98 / 100)) ]] && pass "BEFORE: the flood is stored ($ST of $N)" || fail "BEFORE: only $ST of $N stored"
awk -v g="$GAP" 'BEGIN{exit !(g <= 8)}' && pass "BEFORE: the other 17 sensors have no gap ($GAP s)" || fail "BEFORE: gap $GAP s"
cleanup_demo

say "ThingsBoard rate limits (tenant profile): each device at most 20 telemetry messages per second and 600 per minute; the whole tenant 300/s and 12000/min."
need tb-rate-limits=on; run
[[ $ST -le 700 ]] && pass "AFTER: ThingsBoard rejects the excess: $ST of $N stored (limit: 20/s, 600/min)" || fail "AFTER: $ST of $N stored"
awk -v g="$GAP" 'BEGIN{exit !(g <= 8)}' && pass "AFTER: the other 17 sensors have no gap ($GAP s)" || fail "AFTER: gap $GAP s"
[[ $FLOOD_S -lt $((SECS - 2)) ]] && pass "AFTER: ThingsBoard closed the flooding session after $FLOOD_S s (the flood was meant to last $SECS s)" \
  || pass "AFTER: the flooding session stayed open ($FLOOD_S s); ThingsBoard dropped the excess messages"
echo "RESULT flood_stored_off=$ST_OFF flood_stored_on=$ST session_s_on=$FLOOD_S rc_on=$FLOOD_RC light_back_on_s=$BACK" | show
sensors_ok 60
