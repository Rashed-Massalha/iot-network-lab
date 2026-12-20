#!/usr/bin/env bash
# Demo 14, x509: a stolen access token versus a client certificate per device (MQTT over TLS).
#   BEFORE (tokens): a stolen token is enough to log in as the device.
#   AFTER (X.509): the token no longer works; a connection without a certificate is refused; a
#     certificate from a different, self-made CA (even with CN home-front-door) is refused; only
#     the device's own certificate from the lab CA gets in.
# Usage: demos/14-x509.sh [--quiet]
. "$(dirname "$0")/lib.sh"
title "stolen token versus client certificate"
V=home-front-door
try() {  # DESCRIPTION AUTH -> prints the result line, returns mosquitto_pub's exit code
  local o rc; o="$(mqtt_try home-lights 8883 "$2" "attacker-$$" v1/devices/me/attributes '{"demo14":1}')"; rc=$?
  echo "$1: $([[ $rc == 0 ]] && echo accepted || echo "refused ($o)")" | show; return $rc
}

say "Tokens over TLS: nobody on the line can read the token any more, but whoever has the token (a copied file, a leaked backup) can still log in as the device."
need mqtt-tls=on x509=off
try "home-lights logs in as $V with $V's (stolen) token" token:sensors/tokens/$V.token \
  && pass "BEFORE: the stolen token is enough to log in as $V" || fail "BEFORE: token login failed"

say "X.509: every sensor proves who it is with its own private key. The key never leaves the sensor; ThingsBoard only knows the certificate."
need x509=on
try "same stolen token" token:sensors/tokens/$V.token && fail "AFTER: the token still works" || pass "AFTER: the old token is refused"
try "TLS without a client certificate" none:pki/public && fail "AFTER: login without a certificate works" || pass "AFTER: a connection without a certificate is refused"
[[ -s pki/foreign/client.crt ]] || scripts/pki/pki.sh foreign >/dev/null
openssl x509 -in pki/foreign/client.crt -noout -subject -issuer | show
try "certificate CN=$V from a self-made CA" cert:pki/foreign && fail "AFTER: the foreign certificate works" || pass "AFTER: a certificate from a different CA is refused, even with the right name"
try "$V's own certificate (the real device's key)" cert:pki/sensors/$V && pass "AFTER: only the device's own certificate is accepted (control)" || fail "AFTER: the real certificate is refused"
sensors_ok
