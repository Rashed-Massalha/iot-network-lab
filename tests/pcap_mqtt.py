#!/usr/bin/env python3
"""What an eavesdropper sees in a packet capture (Phase 6 demos and tests).

Reads a pcap file written by tcpdump -w (Ethernet, or "any" = Linux cooked v1/v2), IPv4 only.
Prints one line per finding; access tokens are never printed in full (masked: first 4 chars):
  packets N
  flow SRC > DST PROTO/PORT packets=N        who talks to whom (PORT = 1883, 8883, 51820 or
                                             the lower port), the 12 busiest flows
  mqtt-connect client=ID user=MASKED from IP  MQTT login in clear text (1883)
  mqtt-publish from IP topic=T payload=...    MQTT message in clear text
  tls from IP > IP:PORT handshake=N appdata=N TLS records (content not readable)
  sensor-addresses N: IP ...                  sensor addresses (10.1-3.x.x) seen in IP headers
  search FILE: found|not found                is the content of FILE (a token) anywhere in the
                                              raw bytes of the capture?
Options:
  --tokens-out FILE --client ID   write the clear-text MQTT user name (token) of client ID to
                                  FILE (mode 600) for the demo's "stolen token" step
  --search FILE                   see above
Usage: tests/pcap_mqtt.py CAPTURE.pcap [--tokens-out FILE --client ID] [--search FILE]
"""
import os
import re
import struct
import sys
from collections import Counter

args = sys.argv[1:]
if not args or args[0].startswith("-"):
    sys.exit(__doc__)
path = args[0]
opt = {args[i]: args[i + 1] for i in range(1, len(args) - 1, 2)}
raw = open(path, "rb").read()


def packets(data):
    magic = data[:4]
    if magic in (b"\xd4\xc3\xb2\xa1", b"\x4d\x3c\xb2\xa1"):
        e = "<"
    elif magic in (b"\xa1\xb2\xc3\xd4", b"\xa1\xb2\x3c\x4d"):
        e = ">"
    else:
        sys.exit(f"{path}: not a pcap file (pcapng is not supported; use tcpdump -w)")
    link = struct.unpack(e + "I", data[20:24])[0]
    off = 24
    while off + 16 <= len(data):
        incl = struct.unpack(e + "I", data[off + 8:off + 12])[0]
        frame = data[off + 16:off + 16 + incl]
        off += 16 + incl
        if link == 1:                       # Ethernet (skip VLAN tags)
            et, p = struct.unpack(">H", frame[12:14])[0], 14
            while et == 0x8100 and len(frame) >= p + 4:
                et, p = struct.unpack(">H", frame[p + 2:p + 4])[0], p + 4
        elif link == 113:                   # Linux cooked v1
            et, p = struct.unpack(">H", frame[14:16])[0], 16
        elif link == 276:                   # Linux cooked v2
            et, p = struct.unpack(">H", frame[0:2])[0], 20
        else:
            sys.exit(f"{path}: link type {link} not supported")
        if et == 0x0800:
            yield frame[p:]


def ip_str(b):
    return ".".join(str(x) for x in b)


def mqtt_string(b, i):
    n = struct.unpack(">H", b[i:i + 2])[0]
    return b[i + 2:i + 2 + n], i + 2 + n


def mqtt_messages(b):
    """Yields (type, flags, body) for every complete MQTT control packet in b."""
    i = 0
    while i + 2 <= len(b):
        t, flags = b[i] >> 4, b[i] & 0x0F
        mult, rem, j = 1, 0, i + 1
        while j < len(b):
            rem += (b[j] & 0x7F) * mult
            mult *= 128
            j += 1
            if b[j - 1] & 0x80 == 0:
                break
        if t == 0 or j + rem > len(b) or j - i > 5:
            return
        yield t, flags, b[j:j + rem]
        i = j + rem


def mask(s):
    return (s[:4] + "*" * max(len(s) - 4, 0)) if s else "(none)"


flows, tls = Counter(), {}
connects, publishes, tokens = [], [], {}
sensor_ips = set()
n = 0
SENSOR = re.compile(r"^10\.[123]\.(10|20|30)\.")
for ip in packets(raw):
    n += 1
    ihl = (ip[0] & 0x0F) * 4
    proto, src, dst = ip[9], ip_str(ip[12:16]), ip_str(ip[16:20])
    for a in (src, dst):
        if SENSOR.match(a):
            sensor_ips.add(a)
    l4 = ip[ihl:]
    if proto in (6, 17) and len(l4) >= 8:
        sp, dp = struct.unpack(">HH", l4[:4])
        known = [p for p in (sp, dp) if p in (1883, 8883, 51820)]
        port = known[0] if known else min(sp, dp)
        name = "tcp" if proto == 6 else "udp"
        flows[(src, dst, f"{name}/{port}")] += 1
        if proto == 6:
            payload = l4[(l4[12] >> 4) * 4:]
            if not payload:
                continue
            if 1883 in (sp, dp):
                for t, flags, body in mqtt_messages(payload):
                    try:
                        if t == 1:          # CONNECT
                            _, k = mqtt_string(body, 0)
                            cflags = body[k + 1]
                            cid, k = mqtt_string(body, k + 4)
                            if cflags & 0x04:   # will topic + message
                                _, k = mqtt_string(body, k)
                                _, k = mqtt_string(body, k)
                            user = mqtt_string(body, k)[0].decode(errors="replace") if cflags & 0x80 else ""
                            cid = cid.decode(errors="replace")
                            connects.append((cid, user, src))
                            if user:
                                tokens[cid] = user
                        elif t == 3:        # PUBLISH
                            topic, k = mqtt_string(body, 0)
                            if (flags >> 1) & 3:
                                k += 2
                            publishes.append((src, topic.decode(errors="replace"), body[k:].decode(errors="replace")))
                    except (IndexError, struct.error):
                        pass
            elif 8883 in (sp, dp) and payload[0] in (20, 21, 22, 23) and payload[1:2] == b"\x03":
                key = f"{src} > {dst}:{dp}" if dp == 8883 else f"{src}:{sp} > {dst}"
                c = tls.setdefault(key, Counter())
                k = 0
                while k + 5 <= len(payload) and payload[k] in (20, 21, 22, 23):
                    c[{20: "ccs", 21: "alert", 22: "handshake", 23: "appdata"}[payload[k]]] += 1
                    k += 5 + struct.unpack(">H", payload[k + 3:k + 5])[0]

print(f"packets {n}")
for (s, d, p), c in flows.most_common(12):
    print(f"flow {s} > {d} {p} packets={c}")
for cid, user, src in connects:
    print(f"mqtt-connect client={cid} user={mask(user)} from {src}")
for src, topic, pl in publishes[:6]:
    print(f"mqtt-publish from {src} topic={topic} payload={pl[:90]}")
if len(publishes) > 6:
    print(f"mqtt-publish ... {len(publishes)} messages in total")
for key, c in sorted(tls.items())[:8]:
    print(f"tls from {key} handshake={c['handshake']} appdata={c['appdata']}")
print(f"sensor-addresses {len(sensor_ips)}: {' '.join(sorted(sensor_ips))}")
if "--tokens-out" in opt:
    cid = opt.get("--client", "")
    if cid in tokens:
        fd = os.open(opt["--tokens-out"], os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        os.write(fd, (tokens[cid] + "\n").encode())
        os.close(fd)
        print(f"token of {cid} written to {opt['--tokens-out']} (mode 600)")
    else:
        print(f"no clear-text token of {cid} in the capture")
if "--search" in opt:
    needle = open(opt["--search"], "rb").read().strip()
    print(f"search {opt['--search']}: {'found' if needle and needle in raw else 'not found'}")
