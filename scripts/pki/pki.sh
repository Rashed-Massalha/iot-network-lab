#!/usr/bin/env bash
# Lab PKI (Phase 6): one private certificate authority, a server certificate for ThingsBoard
# and one client certificate per sensor. EC P-256 everywhere (small certificates, fast
# handshakes). Everything lives in pki/ (git-ignored); keys are mode 600 and never printed.
#
#   pki/ca/ca.key, ca.crt                 lab CA, valid 10 years
#   pki/server/server.key, server.crt     ThingsBoard MQTT TLS, CN thingsboard, SAN IP 10.100.0.10, 2 years
#   pki/sensors/<device>/client.key, client.crt, ca.crt    one folder per sensor (bind-mounted
#                                         read-only into that sensor only), CN = device name, 2 years
#   pki/public/ca.crt                     copy of the CA certificate alone (no key next to it),
#                                         for tests and demos that only need to check the server
#   pki/foreign/                          a self-made "attacker" CA and a certificate from it with
#                                         CN home-front-door (demo 14 / test 6: must be refused)
#   pki/issued.txt, pki/revoked.txt       serial numbers, for the record
#
# Usage:
#   scripts/pki/pki.sh                    create whatever is missing (CA, server, all sensors
#                                         in sensors/devices.conf); never overwrites a key
#   scripts/pki/pki.sh sensor NAME        issue a certificate for one (new) sensor
#   scripts/pki/pki.sh renew NAME         new certificate for the SAME key (e.g. before expiry)
#   scripts/pki/pki.sh rekey NAME         new key AND certificate (key lost or stolen)
#   scripts/pki/pki.sh revoke NAME        delete the sensor's key and certificate, note the serial
#                                         in pki/revoked.txt. ThingsBoard has no revocation list:
#                                         the certificate stops working when its device no longer
#                                         has it as credentials (security/x509.sh, or the UI).
#   scripts/pki/pki.sh list               subject, serial and expiry of every certificate
#   scripts/pki/pki.sh foreign            (re)create pki/foreign/
# After renew/rekey/revoke with x509 on: security/x509.sh refresh (updates ThingsBoard).
set -euo pipefail
cd "$(dirname "$0")/../.."
PKI=pki
DAYS_CA=3650 DAYS=730
TB_IP=10.100.0.10
umask 077

git check-ignore -q "$PKI/x.key" || { echo "ERROR: $PKI/ is not git-ignored; refusing to create keys" >&2; exit 1; }
mkdir -p "$PKI/ca" "$PKI/server" "$PKI/sensors"; touch "$PKI/issued.txt" "$PKI/revoked.txt"

newkey() { [[ -s "$1" ]] && return 0; openssl ecparam -name prime256v1 -genkey -noout -out "$1" 2>/dev/null; chmod 600 "$1"; echo "  key   $1 (new)"; }

# sign KEY CRT CN EXT_LINES...   (certificate for an existing key, signed by the CA)
sign() {
  local key=$1 crt=$2 cn=$3 ext; shift 3
  ext="$(mktemp)"; printf '%s\n' "$@" > "$ext"
  openssl req -new -key "$key" -subj "/O=IoT network lab/CN=$cn" 2>/dev/null \
    | openssl x509 -req -CA "$PKI/ca/ca.crt" -CAkey "$PKI/ca/ca.key" -CAcreateserial -CAserial "$PKI/ca/ca.srl" \
        -days $DAYS -sha256 -extfile "$ext" -out "$crt" 2>/dev/null
  rm -f "$ext"; chmod 644 "$crt"
  echo "$(openssl x509 -in "$crt" -noout -serial | cut -d= -f2) $cn $(date -u +%F)" >> "$PKI/issued.txt"
  echo "  cert  $crt ($cn, until $(openssl x509 -in "$crt" -noout -enddate | cut -d= -f2))"
}
ca() {
  if [[ -s "$PKI/ca/ca.crt" ]]; then return 0; fi
  newkey "$PKI/ca/ca.key"
  openssl req -x509 -new -key "$PKI/ca/ca.key" -sha256 -days $DAYS_CA -subj "/O=IoT network lab/CN=IoT lab CA" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -out "$PKI/ca/ca.crt" 2>/dev/null
  chmod 644 "$PKI/ca/ca.crt"; echo "  cert  $PKI/ca/ca.crt (lab CA, 10 years)"
}
public() { mkdir -p "$PKI/public"; chmod 755 "$PKI/public"; cmp -s "$PKI/ca/ca.crt" "$PKI/public/ca.crt" || install -m 644 "$PKI/ca/ca.crt" "$PKI/public/ca.crt"; }
foreign() {  # a CA the lab does not know, and a client certificate from it with a real device name
  local f="$PKI/foreign"; rm -rf "$f"; mkdir -p "$f"
  openssl ecparam -name prime256v1 -genkey -noout -out "$f/foreign-ca.key" 2>/dev/null
  openssl req -x509 -new -key "$f/foreign-ca.key" -sha256 -days 30 -subj "/O=Not the lab/CN=Attacker CA" -out "$f/foreign-ca.crt" 2>/dev/null
  openssl ecparam -name prime256v1 -genkey -noout -out "$f/client.key" 2>/dev/null
  openssl req -new -key "$f/client.key" -subj "/O=IoT network lab/CN=home-front-door" 2>/dev/null \
    | openssl x509 -req -CA "$f/foreign-ca.crt" -CAkey "$f/foreign-ca.key" -CAcreateserial -CAserial "$f/foreign-ca.srl" -days 30 -sha256 -out "$f/client.crt" 2>/dev/null
  install -m 644 "$PKI/ca/ca.crt" "$f/ca.crt"; chmod 600 "$f"/*.key; chmod 755 "$f"
  echo "  foreign CA and client certificate (CN home-front-door) in $f/"
}
server() {
  newkey "$PKI/server/server.key"
  [[ -s "$PKI/server/server.crt" ]] || sign "$PKI/server/server.key" "$PKI/server/server.crt" thingsboard \
    "basicConstraints=critical,CA:FALSE" "keyUsage=critical,digitalSignature" "extendedKeyUsage=serverAuth" \
    "subjectAltName=IP:$TB_IP"
}
sensor() {  # NAME [force]
  local d="$PKI/sensors/$1"; mkdir -p "$d"
  newkey "$d/client.key"
  if [[ ! -s "$d/client.crt" || "${2:-}" == force ]]; then
    sign "$d/client.key" "$d/client.crt" "$1" "basicConstraints=critical,CA:FALSE" \
      "keyUsage=critical,digitalSignature" "extendedKeyUsage=clientAuth"
  fi
  install -m 644 "$PKI/ca/ca.crt" "$d/ca.crt"
  chmod 755 "$d"   # the folder is readable, the key inside is not (600)
}
devices() { awk '!/^[[:space:]]*#/ && NF {print $1}' sensors/devices.conf; }
known() { devices | grep -qx "$1" || { echo "ERROR: $1 is not in sensors/devices.conf" >&2; exit 1; }; }

case "${1:-all}" in
  all)    ca; public; server; for d in $(devices); do sensor "$d"; done; [[ -s $PKI/foreign/client.crt ]] || foreign
          echo "PKI complete: CA, server, $(devices | wc -l) sensors";;
  foreign) ca; foreign;;
  sensor) known "${2:?name}"; ca; sensor "$2";;
  renew)  known "${2:?name}"; sensor "$2" force;;
  rekey)  known "${2:?name}"; rm -f "$PKI/sensors/$2/client.key"; sensor "$2" force;;
  revoke) d="$PKI/sensors/${2:?name}"; [[ -s "$d/client.crt" ]] || { echo "ERROR: no certificate for $2" >&2; exit 1; }
          echo "$(openssl x509 -in "$d/client.crt" -noout -serial | cut -d= -f2) $2 $(date -u +%F)" >> "$PKI/revoked.txt"
          rm -f "$d/client.key" "$d/client.crt"; echo "revoked $2 (serial noted in $PKI/revoked.txt)";;
  list)   for c in "$PKI/ca/ca.crt" "$PKI/server/server.crt" "$PKI"/sensors/*/client.crt; do
            [[ -s "$c" ]] && printf '%-40s %s  serial %s  until %s\n' "$c" "$(openssl x509 -in "$c" -noout -subject -nameopt sep_comma_plus | sed 's/.*CN=//')" \
              "$(openssl x509 -in "$c" -noout -serial | cut -d= -f2)" "$(openssl x509 -in "$c" -noout -enddate | cut -d= -f2)"; done;;
  *) sed -n '2,25p' "$0"; exit 2;;
esac
