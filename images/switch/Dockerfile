# Lab switch image: Alpine 3.22 + iproute2 (ip, bridge) for VLAN-filtering Linux bridges
# (Phase 3) + nftables for MAC allowlisting in the bridge (Phase 5). The switches run
# without a management network, so they cannot install packages at start-up.
#
# Build (on the server, from the repo root):
#   docker build -t iot-lab/switch:1.1 images/switch
# Bump the tag whenever this file changes, and update lab/iot.clab.yml and
# docs/deployment.md to match. 1.0 (Phase 3): iproute2 only. 1.1 (Phase 5): + nftables.
FROM alpine:3.22
RUN apk add --no-cache iproute2 nftables && bridge -V && nft --version
LABEL org.opencontainers.image.title="iot-lab switch" \
      org.opencontainers.image.description="Alpine 3.22 + iproute2 + nftables for VLAN-filtering Linux bridges"
CMD ["sleep", "infinity"]
