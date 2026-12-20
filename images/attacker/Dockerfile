# Attacker toolbox for the security demos (Phase 5; openssl added in Phase 6). For this lab only.
# Used in two ways:
#   - joined to a sensor's network (docker run --rm --network container:clab-iot-home-lights
#     iot-lab/attacker:1.1 ...): attacks come from the real sensor's address
#   - as the lab node rogue-home on sw-home's spare port eth8 (idle until a demo uses it)
# nping (package nmap-nping) is the packet flood tool; FRR is for the rogue router demo;
# openssl (s_client) inspects ThingsBoard's TLS listener; mosquitto-clients for MQTT tests.
#
# Build (on the server, from the repo root):  docker build -t iot-lab/attacker:1.1 images/attacker
FROM alpine:3.22
RUN apk add --no-cache nmap nmap-nping tcpdump mosquitto-clients curl iproute2 frr openssl \
    && nmap --version | head -1 && nping --version && openssl version
LABEL org.opencontainers.image.title="iot-lab attacker" \
      org.opencontainers.image.description="Alpine 3.22 + nmap, nping, tcpdump, mosquitto-clients, curl, iproute2, FRR, openssl"
CMD ["sleep", "infinity"]
