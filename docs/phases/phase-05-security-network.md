# Phase 5 — Security, network layer

**Status:** done · **Date:** 2026-12-20

## 1. Summary

The lab now has nine network security measures. Each is a script that can be switched on and
off (`security/<measure>.sh on|off|status`), and each has a demo that shows the attack
working while the measure is off and failing while it is on. The 18 sensors keep delivering
data in both cases. The default is **all on** (`security/state.conf`).

With everything on, a hacked sensor can send its own telemetry and ping ThingsBoard, but it
cannot reach other VLANs, other sites, the ThingsBoard web page, or the routing protocol,
and it cannot flood ThingsBoard. Failover F1–F4 still works with the same limits as in Phase 4.

Still open: MQTT is not encrypted (Phase 6).

## 2. Plain-language explanation

**Why several layers?** Each measure stops one kind of attack. If one is missing or wrongly
configured, the next one still helps (**defence in depth**). Example: the ACL stops a hacked
light from reaching the door sensor; if the light pretends to be another device, the source
check and the MAC allowlist catch it.

**ACL (access control list).** A list of rules that says which traffic may pass. Phase 3
split each site into VLANs, but the site router still connected them all. The ACL in the
router now blocks traffic from one VLAN to another, and site isolation blocks traffic
between sites.

**Default deny.** Two ways to write a rule list: "block these bad things, allow the rest" or
"allow these good things, block the rest". The second is safer, because nobody has to think
of every bad thing. r-cloud uses it: only MQTT and ping to ThingsBoard pass.

**nftables.** The firewall built into Linux. Rules are in *tables*; each measure has its own
table, so switching one off removes exactly its rules.

**Stateful firewall and connection tracking.** A simple filter looks at each packet alone. A
**stateful** firewall remembers connections in a table (**connection tracking**, *conntrack*).
A sensor may open a connection to ThingsBoard, and the answers are let in because they belong
to it, while ThingsBoard cannot open new connections to sensors. Two consequences:

- Connections that were accepted once stay accepted. So after every toggle the table is
  emptied (`conntrack -F`) and open connections are checked against the new rules. Demo 01
  shows an open connection being cut.
- The firewall must see both directions. In the ISP core, packets may go one way and come
  back another way, so r-isp1 and r-isp2 have no firewall.

**Source address validation.** The sender writes the source address into a packet, so it can
lie. The site router knows which addresses belong to which VLAN and drops everything else.

**Dead VLAN and VLAN hopping.** A free switch port is an open door. **VLAN hopping** means
getting into a VLAN where you do not belong, for example by plugging into a wrongly
configured port or by sending frames that already carry a VLAN tag. Spare ports are now in
VLAN 999, which exists only there: it is not on the trunk and has no gateway. Sensor ports
are plain access ports, and no VLAN is untagged on the trunk, so a device cannot tag itself
into another VLAN.

**MAC allowlist.** Each network card has a MAC address. Each switch port accepts only the
address of the sensor that belongs there. It is checked on the **switch**, because a device
can change its own MAC. It is a hurdle, not proof of identity: an attacker who knows the right
MAC can copy it. Real proof comes with certificates in Phase 6.

**Rogue router.** Routers believe what their neighbours tell them. OSPF had no check of who is
speaking, so a device in a sensor VLAN could join and claim "ThingsBoard's address is here".
Because it announces one exact address (/32) and the real route is for the whole subnet
(/24), the more exact route wins everywhere. Two measures stop it:

- **OSPF authentication (HMAC-SHA256).** All routers share a secret key. Every OSPF packet
  carries a signature calculated from the packet and the key. Without the key nobody can make
  a valid signature. The key itself is never sent.
- **Passive interface.** The router does not speak OSPF toward the sensors at all. The subnet
  is still announced to the other routers.

**MTU and MSS.** A link can carry packets up to a certain size, the **MTU**. TCP agrees on a
segment size at the start, the **MSS** (normally MTU − 40 bytes). If a link in the middle is
smaller, big packets do not fit. A router then answers with ICMP "fragmentation needed", and
the sender uses smaller packets. Firewalls that drop *all* ICMP break this: small messages
work and big ones hang (a *black hole*). So this ICMP message is never dropped, and in
addition the routers lower the MSS during the handshake (**MSS clamping**). This prepares the
WireGuard tunnel in Phase 6, which makes packets bigger.

**Rate limiting.** A flood of connections can overload a server even if every single packet is
allowed. r-cloud therefore counts per sensor address: new connections per second, open
connections, packets per second. It works like a bucket of tokens: each packet takes one, the
bucket refills at a fixed rate, and when it is empty packets are dropped. The **burst** is the
size of the bucket. One sensor that goes mad does not use up the limit of the others.

**Drop logging.** Blocked attacks should be visible. Each dropped packet is logged with the
router and the rule, but at most 10 lines per second per rule. Otherwise the log itself would
be a weapon: a flood could fill the disk.

## 3. Changes

| Where | Change |
|---|---|
| `images/router`, `images/switch`, `images/attacker` | new router image (FRR 10.7.1 + nftables, conntrack, ulogd), switch image 1.1 (+ nftables), attacker toolbox |
| `lab/iot.clab.yml` | new images, baseline loaded at deploy, node `rogue-home` on sw-home eth8 |
| `configs/switches/` | spare ports start in VLAN 999 |
| `configs/security/` | all firewall rules, one file per measure; names per router in `sites/`; rogue router config |
| `security/` | one toggle per measure, `all.sh`, `apply-state.sh`, `state.conf`, `drop-log.sh`, shared `lib.sh` |
| `demos/` | demos 01–10, `run_all.sh`, shared `lib.sh` |
| `tests/` | `phase5.sh`; `run_all.sh` runs phases 0–4 with security off and restores the state; `phase3.sh` knows the spare port and `rogue-home` |
| `.env` | new secret `OSPF_AUTH_KEY` (placeholder in `.env.example`) |
| ThingsBoard | nothing changed; port 8080 is no longer reachable from the lab, host access is the same |

Table of the measures and the rate-limit numbers: `docs/design.md`, "Network-layer security".

## 4. Commands run

On the server, in `~/iot-network-lab`:

```bash
tests/run_all.sh                                        # before Phase 5: all PASS
for i in router:1.0 switch:1.1 attacker:1.0; do docker build -t iot-lab/$i images/${i%:*}; done
printf 'OSPF_AUTH_KEY=%s\n' "$(openssl rand -hex 16)" >> .env      # key not shown
containerlab deploy -t lab/iot.clab.yml --reconfigure
lab/attach-thingsboard.sh
security/apply-state.sh
demos/run_all.sh
tests/run_all.sh
```

No sudo was needed, and no host port was opened or published.

## 5. Test results

Full run of `tests/run_all.sh` (33 min): base 4, Phase 0 28, Phase 1 28, Phase 2 64, Phase 3 44,
Phase 4 39: all PASS with security off. Phase 5: 54 passed, 2 failed. Both failures were in
test 6 and came from the test, not from the network: lowering an MTU resets the OSPF link for
about 6 s, and the test sent its message before routing was back. Fixed (the test now waits
for routing), and test 6 was run again on its own: 3 of 3 PASS.

| # | Test | Result |
|---|---|---|
| 1 | Phases 0–4 with security off | PASS (206 tests) |
| 2 | Toggles | PASS: off twice and on twice change nothing (same rule fingerprint); a measure missing on one router shows `partial`, and `on` repairs only that router; MSS clamping present with everything on and off; no rules on r-isp1 and r-isp2 |
| 3 | All on: sensors | PASS: 18 of 18 active, every key newer than 15 s, largest gap 6 s, 0 reconnects |
| 4 | All on: failover F1–F4 | PASS: 17 of 17 Phase 4 checks; table below |
| 5 | Demos 01–10 | PASS: 10 of 10, every BEFORE and AFTER step (table below) |
| 6 | MTU / MSS | PASS (repeat run): 6000-byte MQTT message stored completely; MSS on r-cloud eth3 9460 both ways (links have MTU 9500); with L1 at MTU 1400, r-home clamps the sensor's MSS to 1360 and the 6000-byte message still arrives |
| 7 | ospf-auth off and on during operation | PASS: about 1.1 s to switch all 6 routers; 0 of 100 pings lost (one every 0.1 s, r-home → r-cloud), no neighbour left Full, 0 sensor reconnects, largest data gap 6 s |
| 8 | Isolation matrix | PASS: measures off, all 36 other-VLAN and 36 other-site pairs reachable (control); on, all 72 blocked; ThingsBoard:1883 reachable from 18 of 18 in both |
| 9 | Redeploy + attach + apply-state | PASS: `apply-state.sh` switched 8 measures (dead-vlan is on from the deploy), `--check` 9 of 9 as in `state.conf`, all 18 sensors delivering |
| 10 | Resources | below |

### Failover with everything on

| Test | Largest gap Home / Factory / Farm | Reconnects | Live data back | Readings lost |
|---|---|---|---|---|
| F1: L2 down 30 s | 6 / 6 / 6 s | 0 | not interrupted | 0 |
| F2: L6 down 30 s | 6 / 6 / 6 s | 0 | not interrupted | 0 |
| F3a: L1 down 15 s | 6 / 6 / 6 s | 0 (connections survived) | Home 9.2 s after repair | 0 |
| F3b: L1 down 90 s | 6 / 6 / 6 s | Home: 6 connections after 34 attempts | Home 10.8 s after repair | 0 |
| F4: ThingsBoard restart | 6 s | 18 connections after 128 attempts, spread over 4 s | 22 s after the attach script | 0 |

Same limits as in Phase 4, and nearly the same numbers. The rate limit did not get in the way of
the reconnects (at most 1 attempt every 2–5 s per sensor), and connection tracking did not
break the connections that survived F3a.

### Demos

| Demo | Off: the attack | On: the result |
|---|---|---|
| 01 vlan-acl | home-lights pings and connects to home-front-door; packets with a faked source leave the site (3 of 3) | ping and TCP blocked; faked packets dropped at r-home (0 of 3); a connection opened before the switch is cut |
| 02 site-isolation | home-lights pings and connects to factory-vibration | both blocked |
| 03 dead-vlan | rogue-home reaches gateway, power meter and ThingsBoard:1883 | reaches nothing, not even the gateway |
| 04 mac-allowlist | with a foreign MAC, home-lights' data still arrives | no data within 15 s; with the real MAC back it recovers in 3 s |
| 05 rogue router | rogue is OSPF neighbour after 12 s; r-home, r-isp1 and r-cloud route 10.100.0.10 to Home; MQTT of all 6 Home sensors arrives at the rogue; ThingsBoard gets no Home data | auth only: neighbour gone after about 30 s, fake route gone, hellos still exchanged but refused; plus passive: no hello reaches the VLAN. Afterwards all 18 deliver, largest stored gap 6–7 s |
| 06 passive hellos | a sensor at each site hears r-*'s hello every 10 s | no hello in 13 s |
| 07 cloud scan | open: 1883, 7070, 8080 (118 others closed) | open: 1883 only (8883 closed, nothing listens yet); 119 ports filtered |
| 08 admin UI | home-lights gets HTTP 200 from :8080 | timeout; from the host still HTTP 200 |
| 09 flood (500 SYN/s, 10 s) | 5000 of 5000 SYNs reach ThingsBoard | 25–27 of 5000 pass (the burst of 5 plus 2/s); other 17 sensors: no gap in both cases |
| 10 drop log | blocked attacks leave no trace | r-home logs `vlan-acl/vlan` and `site-isolation/site` lines; the flood: 4,975 drops, 123–132 lines |

### Resources

| | Phase 4 | Phase 5 (all on) |
|---|---|---|
| RAM used / available | 1.8 / 2.0 GiB | 1.8 / 2.0 GiB |
| ThingsBoard memory | 951 MiB | 907–918 MiB |
| Each router | ~19 MiB | ~19–20 MiB |
| rogue-home | – | < 1 MiB |
| Drop logs | – | 29 kB on r-cloud after the redeploy, others empty |

The firewalls cost no measurable memory or CPU. The 29 kB on r-cloud are ThingsBoard's
retransmissions to the sensors' old connections after the redeploy: those connections no longer
exist, so the firewall drops the packets (about 9 per sensor), which is correct.

## 6. How to check it yourself

Run on the server, in `~/iot-network-lab`:

1. **State:** `security/all.sh status` shows nine times `on`.
2. **One demo with narration:** `demos/05-rogue-router.sh` (about 2 min). Keep the dashboard
   `IoT lab - Home` open: new values stop during the hijack and the gap fills in afterwards.
3. **Try it by hand:**
   ```bash
   docker exec clab-iot-home-lights ping -c 2 10.1.20.11     # blocked
   security/vlan-acl.sh off
   docker exec clab-iot-home-lights ping -c 2 10.1.20.11     # works
   security/vlan-acl.sh on
   security/drop-log.sh r-home 5                             # the blocked pings
   ```
4. **Web page:** `http://<VM_IP>:8080` still opens from your PC.
5. **All demos:** `demos/run_all.sh --quiet`.

## 7. How to undo it

- Switch everything off: `security/all.sh off`. The lab then behaves as in Phase 4 (MSS
  clamping stays, it changes nothing for the sensors). To keep it off after a deploy, write
  `off` in `security/state.conf`.
- Remove it completely: `git revert` the Phase 5 commits, redeploy, attach. Then delete the line
  `OSPF_AUTH_KEY` from `.env` and the images `iot-lab/router:1.0`, `iot-lab/switch:1.1` and
  `iot-lab/attacker:1.0` (`iot-lab/switch:1.0` is still there).

## 8. Problems and open issues

Details of each problem: `docs/problems.md`.

**Corrections to the Phase 5 plan**

| Plan said | What really happens | What was done |
|---|---|---|
| ospf-auth on router-to-router links only; "auth on only: adjacency refused" | the rogue talks to r-home over a VLAN interface, which would still accept it | ospf-auth also covers the VLAN interfaces |
| the rogue hijacks Home's MQTT traffic | OSPF floods the /32 to every router, so Factory and Farm traffic is diverted too (and dropped at r-home by site isolation) | shown in demo 05; no reading lost |
| rate limit: 2 concurrent connections | a connection that died in an outage stays in r-cloud's table for 5 days by default | limit 3, and r-cloud forgets silent connections after 2 min while rate-limit is on |
| drop logs in the kernel log | the kernel ignores `log` in containers (`nf_log_all_netns = 0`; changing it needs sudo) | NFLOG + ulogd, one file per router |
| clamp MSS to the path MTU | every lab link has MTU 9500, so there is nothing to clamp yet | proved with L1 lowered to 1400 for the test |

**Decisions made without asking (small, can be changed)**
- The MAC allowlist leaves spare ports alone (they belong to dead-vlan).
- The packet limit (100/s) counts all packets from a sensor toward ThingsBoard, except ICMP
  "fragmentation needed".
- Source validation is checked before everything else, also for ICMP errors: a correct one never
  comes from a sensor with a foreign address.
- drop-logging also flushes connection tracking, like every firewall toggle (it changes no
  decision, but the rule says every toggle).

**Open issues**
- Sensors in the same VLAN still reach each other, and ARP spoofing inside a VLAN is possible.
  Phase 6's encryption and certificates make that less useful.
- Sensors can still ping the routers' own addresses.
- MQTT is unencrypted; the tokens can be read on any link (Phase 6).
- After a redeploy the measures are off (except dead-vlan and the MSS baseline) until
  `security/apply-state.sh` runs.
- The look of the Phase 4 dashboards still needs a check by eye.
