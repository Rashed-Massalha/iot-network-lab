#!/usr/bin/env bash
# Demo 13, revoke: the smart light is hacked. Respond: revoke its credentials in ThingsBoard
# (security/revoke.sh) and check whether its open MQTT session ends; cut it off at the network
# (security/quarantine.sh); the other 17 sensors keep delivering; then restore it.
#   BEFORE: the light's credentials are valid: it delivers, and a new login with them works.
#   AFTER revoke: ThingsBoard ends the open session (or not: then quarantine is the answer) and
#     refuses every new login. AFTER quarantine: not one packet of the light gets past its router.
# Usage: demos/13-revoke.sh [--quiet]
. "$(dirname "$0")/lib.sh"
. "$PROJECT_DIR/demos/lib7.sh"          # after lib.sh (it sets PROJECT_DIR and cd's there)
title "revoke and quarantine the hacked light"
L=home-lights; KEY=brightness; MP="$(mqtt_port)"
mapfile -t OTHERS < <(others_except $L)
cleanup_demo() { security/quarantine.sh $L off >/dev/null 2>&1; security/revoke.sh $L restore >/dev/null 2>&1; }
session() { on_node $L netstat -tn 2>/dev/null | awk -v p=":$MP\$" '$6 == "ESTABLISHED" && $5 ~ p {print $4}' | head -1; }
# ThingsBoard's side: established TCP connections from the light's address (its /proc/net/tcp;
# after a quarantine the light's own kernel may still list a dead connection as ESTABLISHED,
# because the routers drop its packets silently)
LIP="$(awk -v d=$L '$1 == d {print $4}' sensors/devices.conf)"
LHEX="$(IFS=.; set -- $LIP; printf '%02X%02X%02X%02X' "$4" "$3" "$2" "$1")"
tb_conns() { docker exec thingsboard cat /proc/net/tcp /proc/net/tcp6 2>/dev/null | awk -v h="$LHEX:" '$4 == "01" && index($3, h)' | grep -c .; }
own_auth() { if [[ "$(mode_now)" == x509 ]]; then echo cert:pki/sensors/$L; else echo token:sensors/tokens/$L.token; fi; }
START="$(ms)"

say "The light delivers normally over its own session; its credentials ($(mode_now) mode) are accepted."
S0="$(session)"
age=$(( ($(ms) - $(last_ts $L $KEY)) / 1000 ))
[[ -n "$S0" && $age -le 10 ]] && pass "BEFORE: the light is connected ($S0) and its newest reading is $age s old" || fail "BEFORE: session '$S0', newest reading $age s old"
mqtt_try $L "$MP" "$(own_auth)" "demo13-$$" >/dev/null && pass "BEFORE: a new login with the light's credentials works" || fail "BEFORE: login with the light's credentials refused"

say "Detect: the light is hacked. Respond, step 1: revoke its credentials in ThingsBoard."
security/revoke.sh $L | show
T0="$(ms)"; ended=""
for i in $(seq 1 30); do s="$(session)"; [[ "$s" != "$S0" ]] && { ended=$(( ($(ms) - T0) / 1000 )); break; }; sleep 0.5; done
if [[ -n "$ended" ]]; then
  pass "AFTER revoke: ThingsBoard closed the light's open session within ${ended} s (session was $S0)"
  SESSION_ENDS=yes
else
  echo "the session $S0 is still open 15 s after the revoke" | show
  SESSION_ENDS=no
fi
mqtt_try $L "$MP" "$(own_auth)" "demo13-$$" >/dev/null && fail "AFTER revoke: the old credentials still log in" || pass "AFTER revoke: a new login with the old credentials is refused"
sleep 12
age=$(( ($(ms) - $(last_ts $L $KEY)) / 1000 ))
[[ $age -ge 10 ]] && pass "AFTER revoke: no new data from the light (newest reading $age s old)" || fail "AFTER revoke: the light still delivers (newest reading $age s old)"
grep -E "connection (up|lost)|Connection Refused|not authori" <(docker logs --since 40s "$(c $L)" 2>&1) | tail -3 | show

say "Respond, step 2: quarantine. The light may still attack the network (scan, flood), so its routers drop everything from and to it.$([[ $SESSION_ENDS == no ]] && echo " Here this is also what ends its session.")"
security/quarantine.sh $L on | show
ping_from $L 10.1.30.1 && fail "AFTER quarantine: the light still reaches its gateway" || pass "AFTER quarantine: the light cannot even reach its own gateway"
opens $L $TB_IP "$MP" && fail "AFTER quarantine: the light still opens a connection to ThingsBoard" || pass "AFTER quarantine: no connection to ThingsBoard"
on_node r-home nft list chain inet iot_quarantine drop_q | grep counter | sed 's/^ */r-home drop_q: /' | show
for i in $(seq 1 10); do [[ "$(tb_conns)" == 0 ]] && break; sleep 1; done
n="$(tb_conns)"; [[ $n == 0 ]] && pass "AFTER quarantine: ThingsBoard has no connection from the light ($LIP)" || fail "AFTER quarantine: ThingsBoard still has $n connection(s) from $LIP"
GAP="$(max_gap "$START" "$(ms)" "${OTHERS[@]}")"
awk -v g="$GAP" 'BEGIN{exit !(g <= 8)}' && pass "the other 17 sensors kept delivering (largest gap $GAP s)" || fail "the other 17 sensors: gap $GAP s"

say "Recover: the light is repaired. Lift the quarantine, restore its credentials; it reconnects by itself."
security/quarantine.sh $L off | show
security/revoke.sh $L restore | show
T1="$(ms)"; back=""
for i in $(seq 1 40); do [[ "$(last_ts $L $KEY)" -gt $T1 ]] && { back=$(( ($(ms) - T1) / 1000 )); break; }; sleep 2; done
[[ -n "$back" ]] && pass "AFTER restore: the light delivers again ${back} s later" || fail "AFTER restore: no data from the light within 80 s"
sensors_ok 30
echo "RESULT session_ends_on_credential_change=$SESSION_ENDS${ended:+ after_s=$ended}" | show
