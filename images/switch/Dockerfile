# Lab switch image (Phase 3): Alpine 3.22 + iproute2 (ip, bridge) for VLAN-filtering
# Linux bridges. The switches run without a management network, so they cannot install
# packages at start-up; everything they need is baked in here.
#
# Build (on the server, from the repo root):
#   docker build -t iot-lab/switch:1.0 images/switch
# Bump the tag (1.1, 1.2, ...) whenever this file changes, and update lab/iot.clab.yml
# and docs/deployment.md to match. Built 2026-12-20: iproute2 6.15.0-r0.
FROM alpine:3.22
RUN apk add --no-cache iproute2 && bridge -V
LABEL org.opencontainers.image.title="iot-lab switch" \
      org.opencontainers.image.description="Alpine 3.22 + iproute2 for VLAN-filtering Linux bridges"
CMD ["sleep", "infinity"]
