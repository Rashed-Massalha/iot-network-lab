# Phase 6 — Security, encryption (MQTT over TLS, X.509 per sensor, WireGuard)

Date: 2026-12-21. Status: done. Design: `../design.md`, section "Encryption".

## 1. Summary

Three new security measures, each an on/off script in the Phase 5 framework
(`security/<measure>.sh on|off|status`, wanted state in `security/state.conf`, default **on**):

| Measure | What "on" means |
|---|---|
| **mqtt-tls** | The sensors send MQTT over TLS to 10.100.0.10:8883 and check ThingsBoard's certificate against the lab CA. r-cloud drops plain MQTT (1883) from the site subnets, so nobody can fall back to clear text. |
| **x509** | Every sensor logs in with its own client certificate instead of an access token (needs mqtt-tls). |
| **wireguard** | Each site router has an encrypted tunnel to r-cloud. All traffic between the sensor VLANs and the cloud subnet goes through it; the ISPs only see UDP between router loopbacks. |

Supporting pieces:
- a small lab PKI (`scripts/pki/pki.sh`): one private CA, a server certificate for
  ThingsBoard, one client certificate per sensor (EC P-256)
- ThingsBoard's MQTT TLS listener on 8883, with its key in a Docker volume owned by uid 799
- the sensors read their transport mode (`plain`, `tls`, `x509`) from a file before every
  connect; switching causes exactly one reconnect per sensor, spread by the random 2–5 s delay
- demos 11 (TLS), 12 (WireGuard), 14 (X.509); `tests/phase6.sh` (13 tests)

Result: everything on, all 18 sensors deliver, failover F1–F4 passes unchanged, and no reading
is lost when a measure is switched while the sensors run. Test results in section 5.

## 2. Plain-language explanation

**TLS (Transport Layer Security).** A layer between TCP and the application (here MQTT) that
does two things: it *encrypts* everything, so someone on the line sees only random-looking
bytes, and it *authenticates* the server, so the client knows it talks to the real
ThingsBoard and not to an impostor. HTTPS is HTTP over TLS; "MQTT over TLS" (port 8883) is the
same idea for MQTT. Without TLS (port 1883) every reading and every access token travels as
readable text; demo 11 reads them from a capture on the ISP link.

**Private key and public key.** A key pair is two numbers that belong together. What one key
signs or encrypts, only the other can check or decrypt. The *private key* is kept secret by its
owner (a file with mode 600, never copied). The *public key* may be given to anyone.

**Certificate.** A small signed document that says "this public key belongs to *this name*"
(for example the device name `home-front-door`, or the address 10.100.0.10), valid from/until
a date. The signature comes from a certificate authority. A certificate contains no secret; the
matching private key is the secret.

**Certificate authority (CA).** Someone whose signature everybody involved trusts. On the
internet these are companies; in this lab it is our own private CA, created by
`scripts/pki/pki.sh` (`pki/ca/ca.key` signs, `pki/ca/ca.crt` is given to everyone who must
check signatures). The sensors trust the lab CA and therefore accept ThingsBoard's
certificate, because the lab CA signed it.

**SAN (Subject Alternative Name).** The field of a certificate that lists the names the
certificate is valid for: DNS names or IP addresses. The sensors connect to an IP address, so
the server certificate has `SAN IP:10.100.0.10`, and the sensors check that the address they
dialled is in it. This is what stops a different server, even one with a certificate from the
same CA, from pretending to be ThingsBoard. No `--insecure` anywhere.

**X.509 client authentication.** X.509 is the standard format of certificates. Normally only
the server shows a certificate. With client authentication the *client* shows one too and
proves, with its private key, that the certificate is its own. Here each sensor has its own
certificate (name = device name). ThingsBoard keeps the certificate of each device and lets a
device in only with exactly that certificate. Unlike a token, the secret (the private key) is
never sent over the network, so it cannot be copied from a capture, and the server does not
store it either.

**Access token versus certificate.** A token is like a password: whoever has it *is* the
device. TLS hides it from eavesdroppers, but a copied token file, a backup or a log still
gives full access (demo 14). A certificate login needs the private key, which only the sensor
has.

**VPN (Virtual Private Network).** A way to send traffic through an untrusted network (here
the two ISPs) as if over a private cable: packets are wrapped in an encrypted outer packet at
one end and unwrapped at the other.

**WireGuard.** A modern, small VPN built into the Linux kernel. Each end has a key pair; the
peers know each other's public keys. Packets for the other side go into the interface `wg0`,
are encrypted and sent as UDP (port 51820) to the peer, which decrypts them. "Cryptokey
routing": each peer may only send packets from the addresses it is allowed (`allowed-ips`).
WireGuard also *roams*: when it gets a valid packet from a new address, it sends its answers
there from then on (this caused one problem, section 8).

**Overlay and underlay.** The *underlay* is the real network the packets travel on: OSPF
across r-isp1 and r-isp2, between the router loopbacks. The *overlay* is the virtual network
on top: the tunnels with their own addresses (10.254.0.0/24). The overlay does not care which
way the underlay goes. When an ISP link fails, OSPF finds another way between the loopbacks and
the tunnel keeps working, without the sensors noticing (F1/F2: 0 reconnects).

**MTU (Maximum Transmission Unit).** The largest packet a link carries in one piece. Every
tunnel wraps packets in extra headers (WireGuard over IPv4: 20 IP + 8 UDP + 32 WireGuard = 60
bytes), so a packet that just fits the link no longer fits once wrapped. The tunnel MTU is set
to 1420, the WireGuard default, made for a normal 1500-byte internet path (1500 − 60 = 1440,
1420 also leaves room for an IPv6 underlay). TCP's **MSS** (largest data part of one segment)
is clamped to the tunnel MTU − 40 = 1380 by the always-on MSS rule of Phase 5, so sensors never
send segments too big for the tunnel. The lab's own links are 9500 bytes, so normally nothing
is fragmented; when a link is smaller (test 9: 1400), the router splits the encrypted packets
(WireGuard does not set "don't fragment"), which still works.

**Policy routing.** Normal routing looks only at the destination. Policy routing first checks
rules ("traffic *from* the Home VLANs goes to table 200"), and table 200 says "10.100.0.0/24
through wg0". This puts exactly the sensor-to-cloud traffic into the tunnel, wins over every
OSPF route (even a more specific one, see demo 05), and needs nothing in OSPF.

## 3. Changes

| File | Change |
|---|---|
| `.gitignore` | `/pki/`, `/secrets/`, `sensors/mode/*` (except its README), `demos/captures/`, `*.pcap*`: added **before** any key was created |
| `scripts/pki/pki.sh` (new) | lab PKI: CA (10 years), server (2 years, SAN IP 10.100.0.10), 18 sensors (2 years, CN = device), `pki/public/ca.crt`, a foreign CA for the tests; `sensor`/`renew`/`rekey`/`revoke`/`list`; never overwrites a key |
| `scripts/pki/install_tb_tls.sh` (new) | copies ThingsBoard's certificate and key into the Docker volume `tb-mqtt-tls` (owner 799, key mode 600) with a short-lived root helper container |
| `thingsboard/docker-compose.yml` | `MQTT_SSL_*` variables (TLS listener 8883, PEM), volume `tb-mqtt-tls` read-only at `/etc/iot-tls`; 8883 **not** published on the host |
| `sensors/sensor.sh` | transport mode from `/sensors/mode/transport` before every connect: plain (1883 + token), tls (8883 + CA + token), x509 (8883 + CA + own certificate) |
| `sensors/mode/README.md` (new) | the mode folder, bind-mounted into every sensor |
| `lab/iot.clab.yml` | router image 1.1, attacker 1.1; sensors: mode folder and `pki/sensors/<device>` (read-only); `MQTT_PORT` removed (follows the mode) |
| `images/router/Dockerfile` | 1.1: `wireguard-tools-wg=1.0.20250521-r0` (pinned) |
| `images/attacker/Dockerfile` | 1.1: `openssl` (s_client) |
| `security/mqtt-tls.sh`, `x509.sh`, `wireguard.sh` (new) | the three toggles |
| `configs/security/mqtt-tls.nft`, `wireguard.nft` (new) | r-cloud drops 1883 from the sites; UDP 51820 only between loopbacks |
| `configs/security/sites/*.nft` | `WG_PEERS`, `WG_SELF`; r-cloud's `ISP_IFS` includes `wg0` (cloud-firewall and rate-limit treat the tunnel like an ISP link) |
| `security/lib.sh`, `all.sh`, `apply-state.sh`, `state.conf` | groups `network` / `encryption`; mode helpers, one-reconnect logic, `mqtt_try`, `rotate_token`, capture helpers; off goes in reverse order; three new lines, on |
| `scripts/provision_tb.sh` | accepts devices that use X.509 (keeps their token file) |
| `demos/11-tls.sh`, `12-wireguard.sh`, `14-x509.sh` (new) | before/after demos; captures in `demos/captures/` |
| `demos/03, 05, 07, 09, 10`, `lib.sh`, `run_all.sh` | use the current MQTT port; demo 05 knows about the tunnel; demo 09 counts SYNs arriving over wg0 |
| `tests/pcap_mqtt.py` (new) | reads a capture: flows, MQTT logins/messages, TLS records, token search (tokens masked) |
| `tests/phase6.sh` (new) | 13 tests |
| `tests/phase4.sh` | port from the mode file; ThingsBoard CPU during the F4 reconnect burst |
| `tests/phase5.sh`, `run_all.sh` | Phase 5 runs with the Phase 6 measures off, then Phase 6 |
| docs | this file, `README.md`, `../design.md`, `../deployment.md` (section 15), `../thingsboard-guide.md` (5.2, 6.7, log), `../problems.md`, `../CHANGELOG.md`, `lab/README.md` |

## 4. Commands run

On the server, from `~/iot-network-lab` (keys and tokens are never printed):

```bash
tests/run_all.sh                                   # before starting: all PASS (Phase 5: 56/56)
# .gitignore entries committed first, then:
scripts/pki/pki.sh                                 # CA, server, 18 sensors, public CA, foreign CA
docker build -t iot-lab/router:1.1 images/router
docker build -t iot-lab/attacker:1.1 images/attacker
scripts/pki/install_tb_tls.sh                      # volume tb-mqtt-tls (owner 799, key 600)
(cd thingsboard && docker compose up -d thingsboard-ce)
lab/attach-thingsboard.sh && security/apply-state.sh
containerlab deploy -t lab/iot.clab.yml --reconfigure && lab/attach-thingsboard.sh && security/apply-state.sh
security/mqtt-tls.sh on; demos/11-tls.sh
security/x509.sh on;     demos/14-x509.sh
security/wireguard.sh on; demos/12-wireguard.sh    # WireGuard keys made on first use
tests/run_all.sh
```

## 5. Test results

`tests/run_all.sh`, second full run (2026-12-21, 57 min): base and Phases 0–5 **PASS**
(Phase 4: 39/39 with all security off; Phase 5: 57/57 with the Phase 6 measures off).
Phase 6: 80 of 82, the 2 FAILs are one check (F3b connection count, below), changed and
rerun: `ONLY=failover tests/phase6.sh` **20 passed, 0 failed** (F1–F4 17/17; F3b exactly one new connection per sensor, live data back 16.6 s; F4 6.7 s). The first full run found four
problems; they are fixed (section 8).

| # | Test | Result |
|---|---|---|
| 1 | Earlier phases (0–5) | PASS |
| 2 | PKI: 19 certificates verify against the CA, CN = device name, server SAN `IP:10.100.0.10`, 26 keys mode 600, nothing secret tracked or ever committed, paths git-ignored, ThingsBoard's key owner 799 mode 600 | PASS (9/9) |
| 3 | TLS listener: chain verified with `-verify_ip`; **accepted TLSv1.2** (ECDHE-ECDSA-AES256-GCM-SHA384) **and TLSv1.3** (TLS_AES_256_GCM_SHA384); TLS 1.0 and 1.1 refused | PASS |
| 4 | All 12 measures on: 18/18 active, every key < 15 s old, largest gap 6.0 s in 50 s, exactly one connection per sensor to 8883, none to 1883 | PASS |
| 5 | Downgrade: plain 1883 from a sensor dropped at r-cloud and logged (`mqtt-tls/plain`), full MQTT login over 1883 times out | PASS |
| 6 | X.509: own certificate accepted; no certificate → "identifier rejected"; foreign CA with the right CN → "not authorised"; old token → "not authorised" | PASS |
| 7 | WireGuard: 3 handshakes; 12 s captures on r-isp1 (212 packets) and r-isp2 (96): only UDP 51820 loopback ↔ loopback, 0 sensor addresses; traceroute 10.1.10.1 → 10.254.0.1 → 10.100.0.10 (no ISP hop) | PASS |
| 8 | Failover with everything on: F1 gap 5.0 s and F2 gap 6.0 s, **0 reconnects**; F3a 0 reconnects, live data back 16.2 s; **F3b** live data back 16.1 s (reruns 14.5 s, 16.6 s), nothing lost; **F4** ThingsBoard up after 41 s, live data back 6.4 s after the attach, new connections spread over 4 s, 0 readings lost | PASS after the change (see 8 below) |
| 9 | MTU: tunnel 1420 on all 4 routers, sensor MSS **1380**; TLS + X.509 handshake and a 6000-byte message OK; with L1 at 1400: still OK, the 1480-byte WireGuard packets are fragmented (8 fragments; WireGuard sets no DF) | PASS |
| 10 | Phase 5 demos 01–10 with all Phase 6 measures on; demos 11, 12, 14 | PASS (13/13) |
| 11 | Toggles while the sensors run: each switch exactly one reconnect per sensor, random 2.0–5.0 s delays, new connections spread over 2–4 s, 18/18 on the right port; second run "no change"; x509 refused without mqtt-tls; no data lost (largest gap 6.0 s) | PASS |
| 12 | Redeploy + attach + apply-state: 12/12 measures as wanted, 18 sensors on 8883 with X.509, 3 tunnels up | PASS |
| 13 | Resources (below) | recorded |

**Test 8, F3b:** in one of four F3b runs with TLS + WireGuard, one sensor's connect attempt
opened 2 TCP connections: right when L1 came back the first one did not complete the MQTT
login, and libmosquitto opened a second one inside the same `mosquitto_pub`. Nothing was lost.
The check now allows at most 2 new connections per sensor (more would be a reconnect storm)
and names any extra one.

### Demos (before → after)

| Demo | Before | After |
|---|---|---|
| 11 TLS | capture on r-isp1: home-front-door's access token and all readings readable; a fake "door open" sent with the stolen token is stored | only TLS records (handshake, then encrypted data), the token appears nowhere; after rotating the token the stolen one is refused |
| 12 WireGuard | with TLS only: 12 sensor addresses and their 8883 connections visible on r-isp1; traceroute shows the ISP hop | only UDP 51820 between router loopbacks, 0 sensor addresses; traceroute: gateway, 10.254.0.1, ThingsBoard |
| 14 X.509 | a stolen token logs in as home-front-door | old token, no certificate, and a foreign-CA certificate with the right name are refused; only the device's own certificate works |

### Reconnects with TLS (F3b, F4)

| | Plain MQTT (Phase 4/5) | TLS + X.509 + WireGuard |
|---|---|---|
| F3b live data back after L1 restore | 9.1–10.4 s | 14.5–16.6 s (TCP backoff from a larger RTO, see 8) |
| F4 live data back after attach | 6.7–33.6 s (5 runs; the long ones: sensors whose retry fell just before ThingsBoard could authenticate waited for their next try) | 5.6–6.7 s (3 runs) |
| F4 new connections spread over | 2–5 s | 2–4 s |

### Resources

| | Phase 5 (all network measures) | Phase 6 (all 12 measures) |
|---|---|---|
| RAM used / available | 1.8 GiB / 2.0 GiB | 2.0 GiB / 1.8 GiB |
| ThingsBoard | 907–918 MiB | 1019 MiB |
| each router | about 19 MiB | about 20 MiB |
| ThingsBoard CPU, normal load | 2–4 % of one core | 2 % |
| ThingsBoard CPU, 40 s after the F4 attach | mean 27–30 %, peak 39–51 % | mean 36 %, peak 184 % (about 6 s at 180 %) |

The F4 peak is mostly ThingsBoard starting up, not TLS: the first full run measured the same
6 s at about 180 % in Phase 4, with plain MQTT and all security off. 18 TLS handshakes with
EC P-256 keys are a small part of it. No swap, 1.8 GiB still free.

## 6. How to check it yourself

```bash
security/all.sh status encryption          # mqtt-tls: on, x509: on, wireguard: on
cat sensors/mode/transport                 # x509
scripts/pki/pki.sh list                    # certificates and expiry dates
scripts/pki/install_tb_tls.sh --check      # the key in ThingsBoard's volume: owner 799, mode 600
docker exec clab-iot-home-lights netstat -tn | grep 10.100.0.10    # one connection to :8883
docker exec clab-iot-r-cloud wg show                                # 3 peers, recent handshakes
docker exec clab-iot-r-home ip rule show pref 100                   # what goes into the tunnel
docker run --rm --network container:clab-iot-home-lights iot-lab/attacker:1.1 \
  traceroute -I -n 10.100.0.10              # 10.1.30.1, 10.254.0.1, 10.100.0.10: no ISP hop
demos/11-tls.sh; demos/12-wireguard.sh; demos/14-x509.sh
ONLY="pki tls_listener x509 wireguard" tests/phase6.sh              # about 3 min
```

**Looking at the captures in Wireshark** (for the presentation). The demos save them in
`demos/captures/` (git-ignored, mode 600). `11-before.pcap` contains every Home sensor's
access token in clear text: never commit, mail or upload it; delete it after the
presentation (`rm demos/captures/*.pcap`).
- Copy one to your PC: `scp cloudstudent@<VM_IP>:iot-network-lab/demos/captures/11-before.pcap .`
  and open it in Wireshark. Port 1883 is decoded as MQTT automatically: filter `mqtt`, open a
  "Connect Command" packet: "User Name" is the token; "Publish Message" shows the JSON reading.
- `11-after.pcap`: filter `tcp.port == 8883`, then *Decode As…* → TLS if Wireshark does not do
  it by itself: "Client Hello", "Server Hello", then only "Application Data".
- `12-before.pcap` vs `12-after.pcap`: *Statistics → Conversations → IPv4* shows the sensor
  addresses (before) or only the loopback pairs on UDP 51820 (after). Filter `wg` decodes
  WireGuard (handshake initiation/response, transport data).
- Live instead of a file: in VS Code connected to the VM over SSH, the Containerlab extension
  lists the lab's nodes and interfaces and has a capture action on an interface (for example
  `r-isp1` eth1); it hands the packets to Wireshark on your PC. It needs Wireshark (or the
  extension's capture helper) installed; the saved files above work without it.

## 7. How to undo it

- Switch off, keep everything installed: `security/x509.sh off; security/mqtt-tls.sh off;
  security/wireguard.sh off`, and set the three lines in `security/state.conf` to `off`.
  The sensors go back to plain MQTT with their (unchanged) tokens.
- Remove completely: the above, then `git revert` the Phase 6 commits, redeploy the lab
  (router image 1.0), recreate ThingsBoard (`docker compose up -d`; then attach and
  apply-state), `docker volume rm tb-mqtt-tls`, and delete `pki/`, `secrets/` and
  `demos/captures/` (they only exist on the server, git-ignored).

## 8. Problems and open issues

Details in `../problems.md`.
- **The volume mount at `/config/...` broke ThingsBoard's start.** The image looks for its
  own files under `/config` if that folder exists; the mount created it empty. Moved to
  `/etc/iot-tls`.
- **WireGuard roaming learned a wrong address.** Started in the wrong order, the first
  handshake left from an interface address, the peers adopted it, and the loopback-only
  firewall then dropped the tunnel. The script now sets the loopback source and the firewall
  before the tunnel exists, and `status` checks that every endpoint is a loopback.
- **Traceroute answers from r-cloud left the tunnel** (source = a link address).
  `icmp_errors_use_inbound_ifaddr` makes r-cloud answer from wg0's address, which is routed
  back into the tunnel.
- **Change from the plan: policy routing instead of plain static routes.** A static
  10.100.0.0/24 route would lose against a more specific OSPF route, such as the rogue's /32 in
  demo 05. Policy rules come first; on r-cloud, traffic out of the tunnels may only go to eth3.
  Demo 05 therefore shows, with WireGuard on, that the rogue's route is accepted but no sensor
  traffic reaches it.
- **ThingsBoard does not require client certificates at the TLS handshake.** It asks for one
  but accepts a connection without; the check happens at the MQTT login: an unknown or
  foreign-CA certificate gets "not authorised", no certificate and no token gets "identifier
  rejected". ThingsBoard matches the certificate itself (a hash), not the CA chain or the CN.
  So revoking = removing the certificate from the device (there is no CRL).
- **Found by the first full test run, fixed:** status checks of wireguard, ospf-auth and
  ospf-passive failed now and then (`grep -q` + pipefail); Phase 5's demos switched the Phase 6
  measures back on (new `IOT_STATE_CONF`); demo 01 looked for the spoofed packets on eth1 while
  WireGuard carried them; F4 missed a sensor that connected during the attach script.
- **Change from the plan / test limit:** with TLS or WireGuard, the Home sensors deliver live
  data 12–16 s after L1 is back (plain: 8–10 s), because TCP's growing retransmission waits
  start from a slightly larger RTO (201–234 ms instead of 201 ms). The F3 limit is 20 s in
  that case (15 s for plain MQTT). Nothing is lost, F3a keeps its connections.
- **TLS versions:** `MQTT_SSL_PROTOCOL` only picks the protocol family; measured: TLS 1.2 and
  1.3 accepted, 1.0 and 1.1 refused (the Java runtime's defaults). Nothing else to set.
- **Open:** traffic between sensors of the same VLAN, ARP spoofing and pings to router
  addresses are unchanged (Phase 5 limits). The token files still exist (needed to switch
  x509 off); with x509 on they no longer log anyone in. Certificates expire on 2028-12-19;
  renewing is a manual step (`scripts/pki/pki.sh renew <device>`, `security/x509.sh refresh`).
  After a redeploy the three measures are off until `security/apply-state.sh` runs, as in
  Phase 5. The dashboard eye-check from Phase 4 is still yours to do.
