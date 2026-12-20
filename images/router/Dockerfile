# Lab router image (Phase 5, WireGuard added in Phase 6): FRR 10.7.1 plus the tools the stock
# image lacks.
#   nftables            nft: the firewall rules in configs/security/
#   conntrack-tools     conntrack -F after every firewall toggle
#   ulogd               writes the kernel's NFLOG messages (drop logging) to a file
#   wireguard-tools-wg  wg: configures the WireGuard tunnels (security/wireguard.sh). Only the
#                       wg tool; the tunnel itself is the host kernel's WireGuard module.
# Routers have no management network, so nothing can be installed at start-up.
#
# Build (on the server, from the repo root):  docker build -t iot-lab/router:1.1 images/router
# Bump the tag whenever this file changes; update lab/iot.clab.yml and docs/deployment.md.
FROM quay.io/frrouting/frr:10.7.1
RUN apk add --no-cache nftables conntrack-tools ulogd wireguard-tools-wg=1.0.20250521-r0 \
    && nft --version && conntrack --version && ulogd --version && wg --version
COPY ulogd.conf /etc/ulogd-iot.conf
COPY drop-logger.sh /usr/local/bin/drop-logger.sh
LABEL org.opencontainers.image.title="iot-lab router" \
      org.opencontainers.image.description="FRR 10.7.1 + nftables, conntrack-tools, ulogd, wireguard-tools (wg)"
