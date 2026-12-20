#!/usr/bin/env bash
# Copies ThingsBoard's MQTT TLS certificate and key into the Docker volume tb-mqtt-tls (Phase 6).
#
# Why a volume: ThingsBoard runs as uid 799 and must read its key. A bind mount from the repo
# would need the key file to be readable by uid 799, i.e. world-readable or owned by 799 (that
# needs sudo). Instead a short-lived root helper container copies the files into a named volume
# and sets owner 799 and mode 600 there. The volume lives in Docker's storage, which only root
# and the docker group can read, and is mounted read-only into ThingsBoard.
#
# Idempotent. Run it after scripts/pki/pki.sh, and again after renewing the server certificate
# (then restart ThingsBoard: cd thingsboard && docker compose up -d, attach, apply-state).
# Usage: scripts/pki/install_tb_tls.sh [--check]
set -euo pipefail
cd "$(dirname "$0")/../.."
VOL=tb-mqtt-tls
[[ -s pki/server/server.key && -s pki/server/server.crt ]] || { echo "ERROR: run scripts/pki/pki.sh first" >&2; exit 1; }
docker volume inspect "$VOL" >/dev/null 2>&1 || { docker volume create "$VOL" >/dev/null; echo "volume $VOL created"; }
run() { docker run --rm --network none -v "$VOL:/tls" -v "$PWD/pki/server:/src:ro" alpine:3.22 sh -c "$1"; }
state="$(run 'cmp -s /src/server.crt /tls/server.crt && cmp -s /src/server.key /tls/server.key && echo same || echo differ')"
if [[ "${1:-}" == --check ]]; then
  run 'stat -c "%n owner %u mode %a" /tls/server.crt /tls/server.key'; echo "volume $VOL: $state as pki/server/"; exit 0
fi
if [[ $state == same ]]; then echo "volume $VOL: certificate and key already up to date"; exit 0; fi
run 'install -o 799 -g 799 -m 644 /src/server.crt /tls/server.crt && install -o 799 -g 799 -m 600 /src/server.key /tls/server.key'
echo "volume $VOL: server.crt (644) and server.key (600) installed, owner uid 799"
echo "restart ThingsBoard to load them: (cd thingsboard && docker compose up -d), then lab/attach-thingsboard.sh and security/apply-state.sh"
