#!/usr/bin/env bash
# Installs the base software for the IoT network lab on Ubuntu 24.04:
#   - Docker Engine + Docker Compose plugin (from Docker's official, GPG-signed apt repo)
#   - containerlab (official GitHub release .deb, verified against the release's checksums.txt)
# and lets the given user run docker and containerlab without sudo.
#
# Run as root:   sudo bash scripts/install_base.sh [USER]
# USER defaults to the user who called sudo. Log out and back in afterwards
# so the new group memberships (docker, clab_admins) take effect.
set -euo pipefail

CLAB_VERSION="${CLAB_VERSION:-0.83.0}"
TARGET_USER="${1:-${SUDO_USER:-}}"

if [[ $EUID -ne 0 ]]; then
  echo "Run this with sudo: sudo bash $0" >&2
  exit 1
fi
if [[ -z "$TARGET_USER" ]]; then
  echo "Could not determine the target user; pass it as the first argument." >&2
  exit 1
fi

echo "==> Installing prerequisites"
apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ca-certificates curl jq

echo "==> Adding Docker's official apt repository"
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
. /etc/os-release
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
  > /etc/apt/sources.list.d/docker.list
apt-get update -qq

echo "==> Installing Docker Engine and Compose plugin"
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
  docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker

echo "==> Installing containerlab ${CLAB_VERSION} (checksum-verified .deb)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
base="https://github.com/srl-labs/containerlab/releases/download/v${CLAB_VERSION}"
deb="containerlab_${CLAB_VERSION}_linux_amd64.deb"
curl -fsSL -o "$tmp/$deb" "$base/$deb"
curl -fsSL -o "$tmp/checksums.txt" "$base/checksums.txt"
(cd "$tmp" && grep " ${deb}\$" checksums.txt | sha256sum -c -)
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$tmp/$deb"

echo "==> Granting ${TARGET_USER} access to docker and containerlab without sudo"
usermod -aG docker "$TARGET_USER"
if getent group clab_admins >/dev/null; then
  usermod -aG clab_admins "$TARGET_USER"
fi

echo
docker --version
docker compose version
containerlab version | grep -iE "version|commit" || true
echo
echo "Done. Log out and back in (or reconnect SSH) so the group changes take effect."
