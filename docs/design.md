# Project design

The full target design. Every phase builds a part of it; see `docs/phases/` for what
is actually built so far. Source: `docs/IoT network lab security plan.docx`.

## Goal

A Containerlab network of 3 sites whose IoT sensors send telemetry over MQTT, through a
routed multi-ISP network, to ThingsBoard in a cloud subnet, with layered security that
can be demonstrated switched off and on.

## Topology

```
   HOME (site 1)          FACTORY (site 2)          FARM (site 3)
   6 sensors              6 sensors                 6 sensors
      |                      |                          |
   sw-home                sw-factory                 sw-farm      VLANs 10/20/30, 802.1Q trunk up
      |                      |                          |
   r-home                 r-factory                  r-farm
      | L1                L2 |     | L3                 | L4
   r-isp1 ------------------+     +----------------- r-isp2
      |  \_______________ L5 (backup) ______________/   |
      | L6                                           L7 |
      +----------------------- r-cloud -----------------+
                                  |  10.100.0.0/24
                         ThingsBoard 10.100.0.10   (PostgreSQL stays on ThingsBoard's
                                                    private Docker network)
```

- **Sites:** Home, Factory, Farm. Each site has 6 sensor containers plugged into one
  switch, split into 3 VLANs of 2 sensors. The switch trunks all 3 VLANs (802.1Q) to the
  site router, which has one sub-interface (gateway) per VLAN ("router-on-a-stick").

  | Site | VLAN 10 | VLAN 20 | VLAN 30 |
  |---|---|---|---|
  | Home | climate: temperature, humidity | security: front door, garage door | utilities: lights, power meter |
  | Factory | machines: vibration, motor temp | process: pressure, flow | safety: gas leak, smoke |
  | Farm | soil: moisture, soil pH | weather: humidity, wind speed | irrigation: tank level, water flow |

  VLAN numbers are local to each site: Home VLAN 10 and Factory VLAN 10 are separate networks.
- **Core:** r-isp1 and r-isp2. Home connects to ISP 1, Farm to ISP 2, Factory to both.
  A backup link joins ISP 1 and ISP 2. Both ISPs connect to r-cloud.
- **Cloud:** r-cloud, and behind it ThingsBoard at 10.100.0.10 (attached with containerlab
  `ext-container`). PostgreSQL stays on ThingsBoard's private Docker network, never in the lab.
- **Routing:** FRR, OSPF area 0, fast timers.
- **Nodes:** routers r-home, r-factory, r-farm, r-isp1, r-isp2, r-cloud (6);
  switches sw-home, sw-factory, sw-farm (3); sensors (18).

## Addressing

- **Sensor VLANs:** `10.<site>.<vlan>.0/24`, site 1 = Home, 2 = Factory, 3 = Farm;
  VLANs 10, 20, 30. Gateway `.1`, sensors from `.11`.
- **Router-to-router links:** /30 subnets from 10.0.0.0/24 (plan below).
- **Router loopbacks:** `10.255.0.X/32`, also the OSPF router ID.
- **Cloud subnet:** 10.100.0.0/24, r-cloud `.1`, ThingsBoard `.10`.

### Router links (fixed interface numbers)

| Link | Side A | Side B | Subnet | OSPF cost |
|---|---|---|---|---|
| L1 | r-home eth1 10.0.0.1 | r-isp1 eth1 10.0.0.2 | 10.0.0.0/30 | 10 |
| L2 | r-factory eth1 10.0.0.5 | r-isp1 eth2 10.0.0.6 | 10.0.0.4/30 | 10 |
| L3 | r-factory eth2 10.0.0.9 | r-isp2 eth1 10.0.0.10 | 10.0.0.8/30 | 20 |
| L4 | r-farm eth1 10.0.0.13 | r-isp2 eth2 10.0.0.14 | 10.0.0.12/30 | 10 |
| L5 (backup) | r-isp1 eth3 10.0.0.17 | r-isp2 eth3 10.0.0.18 | 10.0.0.16/30 | 25 |
| L6 | r-isp1 eth4 10.0.0.21 | r-cloud eth1 10.0.0.22 | 10.0.0.20/30 | 10 |
| L7 | r-isp2 eth4 10.0.0.25 | r-cloud eth2 10.0.0.26 | 10.0.0.24/30 | 10 |

Trunks to the site switches (Phase 3): r-home eth2, r-factory eth3, r-farm eth2.

### Site LANs (built in Phase 3)

Per site: switch `sw-<site>` (Linux bridge `br0`, VLAN filtering, image `iot-lab/switch:1.1`),
6 sensors, router-on-a-stick on the site router.

| Switch port | Role | VLAN |
|---|---|---|
| eth1, eth2 | access (untagged, PVID) | 10 |
| eth3, eth4 | access (untagged, PVID) | 20 |
| eth5, eth6 | access (untagged, PVID) | 30 |
| eth7 | trunk to the site router (802.1Q tagged) | 10, 20, 30 |
| eth8+ | spare ports (Phase 5). sw-home eth8 = attacker node `rogue-home` (MAC `02:00:01:99:00:66`, no address until a demo uses it) | 999 (dead VLAN; 30 while `dead-vlan` is off) |

- No port is in VLAN 1 (`vlan_default_pvid 0`). Port maps: `configs/switches/sw-<site>.conf`.
- Site router sub-interfaces `<trunk>.10/.20/.30` (eth2.x on r-home and r-farm, eth3.x on
  r-factory) hold the gateways `10.<site>.<vlan>.1/24`, in OSPF area 0. They are not passive
  yet (passive OSPF is a Phase 5 toggle). The sub-interfaces are created by
  `configs/frr/common/vlan-subifs.sh` (containerlab `exec`); the addresses are in `frr.conf`.
- Sensors: `eclipse-mosquitto:2`, eth1 only, default route via the VLAN gateway.

### Sensor table and fixed MAC addresses

Scheme `02:00:0S:VV:00:HH`: S = site, VV = VLAN, HH = last octet of the IP (`02` =
locally administered). Set per link endpoint in `lab/iot.clab.yml`; Phase 5's MAC
allowlisting depends on them. The router trunk ports are fixed as well, so the gateway MAC
of every VLAN at a site is known.

| Site | Sensor | VLAN | IP | Switch port | MAC (eth1) |
|---|---|---|---|---|---|
| Home | home-temperature | 10 | 10.1.10.11 | sw-home eth1 | `02:00:01:10:00:11` |
| Home | home-humidity | 10 | 10.1.10.12 | sw-home eth2 | `02:00:01:10:00:12` |
| Home | home-front-door | 20 | 10.1.20.11 | sw-home eth3 | `02:00:01:20:00:11` |
| Home | home-garage-door | 20 | 10.1.20.12 | sw-home eth4 | `02:00:01:20:00:12` |
| Home | home-lights | 30 | 10.1.30.11 | sw-home eth5 | `02:00:01:30:00:11` |
| Home | home-power-meter | 30 | 10.1.30.12 | sw-home eth6 | `02:00:01:30:00:12` |
| Factory | factory-vibration | 10 | 10.2.10.11 | sw-factory eth1 | `02:00:02:10:00:11` |
| Factory | factory-motor-temp | 10 | 10.2.10.12 | sw-factory eth2 | `02:00:02:10:00:12` |
| Factory | factory-pressure | 20 | 10.2.20.11 | sw-factory eth3 | `02:00:02:20:00:11` |
| Factory | factory-flow | 20 | 10.2.20.12 | sw-factory eth4 | `02:00:02:20:00:12` |
| Factory | factory-gas-leak | 30 | 10.2.30.11 | sw-factory eth5 | `02:00:02:30:00:11` |
| Factory | factory-smoke | 30 | 10.2.30.12 | sw-factory eth6 | `02:00:02:30:00:12` |
| Farm | farm-moisture | 10 | 10.3.10.11 | sw-farm eth1 | `02:00:03:10:00:11` |
| Farm | farm-soil-ph | 10 | 10.3.10.12 | sw-farm eth2 | `02:00:03:10:00:12` |
| Farm | farm-humidity | 20 | 10.3.20.11 | sw-farm eth3 | `02:00:03:20:00:11` |
| Farm | farm-wind-speed | 20 | 10.3.20.12 | sw-farm eth4 | `02:00:03:20:00:12` |
| Farm | farm-tank-level | 30 | 10.3.30.11 | sw-farm eth5 | `02:00:03:30:00:11` |
| Farm | farm-water-flow | 30 | 10.3.30.12 | sw-farm eth6 | `02:00:03:30:00:12` |
| Home | r-home eth2 (gateway, all VLANs) | 10/20/30 | 10.1.x.1 | sw-home eth7 | `02:00:01:00:00:01` |
| Factory | r-factory eth3 (gateway, all VLANs) | 10/20/30 | 10.2.x.1 | sw-factory eth7 | `02:00:02:00:00:01` |
| Farm | r-farm eth2 (gateway, all VLANs) | 10/20/30 | 10.3.x.1 | sw-farm eth7 | `02:00:03:00:00:01` |

### No management network (Phase 3)

Every lab node (routers, switches, sensors) runs with `network-mode: none`: only `lo` and
its lab links, no containerlab management `eth0`, no route out of the lab. The only path
between the lab and the host is ThingsBoard's own Docker network, behind r-cloud. Admin
access uses `docker exec` / `vtysh`. Before this change the routers reached the host's
published port 8080 and the sensors' packets leaked out through their router's eth0
(measured in `docs/phases/phase-03-sites.md`, test 9).

### Cloud subnet (built in Phase 2)

| Side | Interface | Address |
|---|---|---|
| r-cloud | eth3 | 10.100.0.1/24 (OSPF area 0, passive) |
| ThingsBoard (container `thingsboard`) | eth1 | 10.100.0.10/24 |

- Attached as a containerlab `ext-container` node: the Compose container keeps running
  outside containerlab's control; containerlab only plugs the veth into it.
- ThingsBoard gets ONE extra route, `10.0.0.0/8 via 10.100.0.1`. Its default route stays on
  its Docker network (172.18.0.0/16) for PostgreSQL and host access (8080, 127.0.0.1:1883).
- PostgreSQL never joins the lab.
- The address and route are set from outside by `lab/attach-thingsboard.sh` (netshoot in
  ThingsBoard's namespace with NET_ADMIN); the tb-node image has no `ip` tool and runs as
  a non-root user, and ThingsBoard gets no extra privileges.
- Order: ThingsBoard → lab → attach script. Rerun the attach script after any ThingsBoard
  restart (a new network namespace deletes the link).
- No host Docker network overlaps 10.0.0.0/8 (checked 2026-12-20).

### Loopbacks (OSPF router IDs)

| Router | Loopback |
|---|---|
| r-home | 10.255.0.1 |
| r-factory | 10.255.0.2 |
| r-farm | 10.255.0.3 |
| r-isp1 | 10.255.0.11 |
| r-isp2 | 10.255.0.12 |
| r-cloud | 10.255.0.21 |

Why the costs: normally Home goes Home → ISP 1 → cloud, Farm goes Farm → ISP 2 → cloud,
and Factory prefers ISP 1 (cost 20 vs. 30 via ISP 2). The ISP 1 – ISP 2 link (cost 25)
is used only when another link fails.

Why L5 is 25 and not 100 (changed in Phase 1, 2026-12-20): Factory is dual-homed, so
OSPF also sees a path between the two ISPs *through the Factory site router*, costing
L2 + L3 = 10 + 20 = 30. With L5 at 100, losing L6 sent Home's traffic through r-factory
(total 50) instead of over the backup link (120), so a customer site carried other
sites' traffic and, from Phase 5, would hit Factory's firewall. L5 must cost less than
30 to win; at 25 the backup path costs 10 + 25 + 10 = 45 < 50. It still loses every
normal comparison (for example ISP 1 → cloud: direct 10 vs. 25 + 10 = 35), so it is
still only used when a link fails. The same holds for Farm when L7 fails.

## Phases

0. Prep.
1. Core network (routers + OSPF).
2. Cloud attachment (ThingsBoard inside the lab).
3. Sites, switches, VLANs, sensor containers.
4. Sensors sending data (persistent `mosquitto_pub -l` with a restart loop), devices and
   dashboards in ThingsBoard, failover tests.
5. Security: network layer.
6. Security: encryption (TLS, X.509, WireGuard).
7. Security: ThingsBoard application layer.
8. Demo packaging.

## Security measures

Built in Phases 5–7, each with an on/off toggle and a before/after test:

- inter-VLAN and site-to-site ACLs
- dead VLAN for unused switch ports
- MAC allowlisting
- rate-limited drop logging
- OSPF authentication
- passive OSPF on sensor interfaces
- MQTT over TLS (8883)
- WireGuard site-to-cloud
- MSS clamping with ICMP "packet too big" allowed
- default-deny firewall on r-cloud
- admin UI (8080) reachable from management only
- network rate limiting
- per-sensor credentials with revocation
- X.509 certificates
- ThingsBoard message rate limits
- one ThingsBoard customer per site
- inactivity and anomaly alarms
- no default passwords

## Network-layer security (built in Phase 5)

Nine independent toggles, `security/<measure>.sh on|off|status`. The wanted state is in
`security/state.conf` (all on). Rules are in `configs/security/`.

| Measure | Where | "On" means |
|---|---|---|
| vlan-acl | r-home, r-factory, r-farm | nothing is routed from one VLAN to another at the same site; a packet from a VLAN must have a source address of that VLAN |
| site-isolation | r-home, r-factory, r-farm | nothing from sensors to other sites' subnets, nothing from other sites to sensors |
| dead-vlan | switches | spare ports in VLAN 999: no gateway, not on the trunk |
| mac-allowlist | switches | each sensor port accepts only its sensor's fixed MAC (nftables, bridge family) |
| drop-logging | r-home, r-factory, r-farm, r-cloud | every drop is logged as `<router> <measure>/<rule>`, at most 10 lines/s per rule |
| ospf-passive | r-home, r-factory, r-farm | no OSPF on the VLAN interfaces; the subnets stay announced |
| ospf-auth | all 6 routers | HMAC-SHA256 on every router link **and** on the VLAN interfaces |
| cloud-firewall | r-cloud | default deny; only site subnets to 10.100.0.10 on TCP 1883/8883 and ping, plus replies |
| rate-limit | r-cloud | per sensor address, see below |

**Always on (not a toggle):** MSS clamping on the four firewalled routers
(`configs/security/baseline.nft`, loaded at deploy). In addition, every filter accepts ICMP
"fragmentation needed" and errors of tracked connections before it drops anything. In
nftables an *accept* in one table cannot overrule a *drop* in another, so this rule has to be
in each filter.

**How the toggles work**
- Each measure is one nftables table, `iot_<measure>`. On = table loaded, off = table
  deleted, so measures never touch each other's rules.
- Every change to a router's firewall flushes connection tracking (`conntrack -F`), so open
  connections are checked against the new rules. Allowed ones continue: the next packet
  creates a new entry.
- No firewall and no connection tracking on r-isp1 and r-isp2: after a reroute, the two
  directions of a connection may use different ISPs, and a stateful firewall that sees only
  one direction drops it.
- OSPF settings are made at runtime with vtysh and never saved, so the key is not in git.

### Rate limits

| Limit (per source address, on r-cloud) | Value | Normal sensor | Why |
|---|---|---|---|
| New connections to 1883/8883 | 2 per second, burst 5 | 0; while reconnecting one SYN every 1-5 s | the restart loop waits 2-5 s between attempts, so it stays below the limit even in an outage |
| Open connections | 3 | 1 | the live one, one left over from an outage, one being opened |
| Packets | 100 per second, burst 500 | about 1 per second | leaves room for resending a backlog (up to 720 readings after an hour); TCP resends what is dropped |

- The first and the third limit are checked before connection tracking, so a flood does not
  fill the connection table.
- While rate-limit is on, r-cloud forgets a silent TCP connection after 2 minutes instead of
  5 days. Otherwise connections that died in an outage would count against the limit of 3 and
  lock the sensor out. A live connection sends a keepalive every 30 s.
- The plan's example was 2 open connections. 3 was chosen because two outages shortly after
  each other can leave two dead connections.

### Known limits of the network layer

- Sensors in the **same** VLAN can still reach each other: that traffic stays on the switch
  and never passes the router. ARP spoofing inside a VLAN is possible too; the MAC allowlist
  checks the frame's sender, not the content of ARP messages.
- Sensors can still ping the routers' own addresses (gateways, links, loopbacks).
- MQTT was unencrypted until Phase 6 (see "Encryption").

## Encryption (built in Phase 6)

Three more toggles in the same framework (`security/all.sh status encryption`):

| Measure | Where | "On" means |
|---|---|---|
| mqtt-tls | sensors, ThingsBoard, r-cloud | sensors use MQTT over TLS (8883) and verify ThingsBoard's certificate (lab CA, SAN IP 10.100.0.10); r-cloud drops 1883 from the site subnets (`iot_mqtt_tls`, logged) |
| x509 | sensors, ThingsBoard | each device's credentials are its own X.509 certificate (CN = device name); no token; needs mqtt-tls |
| wireguard | r-home, r-factory, r-farm, r-cloud | one tunnel per site router to r-cloud, between loopbacks; site VLANs ↔ 10.100.0.0/24 only through the tunnels |

**PKI** (`scripts/pki/pki.sh`, all files in the git-ignored `pki/`): one lab CA (EC P-256,
10 years), server certificate `CN=thingsboard`, `SAN IP:10.100.0.10` (2 years), one client
certificate per sensor (`CN=<device>`, 2 years, 696 bytes). EC P-256 instead of RSA: smaller
certificates (fewer bytes in every handshake, fits easily in one segment) and cheaper
handshakes when 18 sensors reconnect at once (F4).

**ThingsBoard's key** must be readable by uid 799 (ThingsBoard) but not by others. It lives
in the Docker volume `tb-mqtt-tls` (owner 799, mode 600), filled by a short-lived root helper
container (`scripts/pki/install_tb_tls.sh`) and mounted read-only at `/etc/iot-tls`. No sudo,
nothing world-readable in the repo folder, port 8883 not published on the host.

**Sensor transport mode:** `sensors/mode/transport` (`plain`/`tls`/`x509`), bind-mounted into
all sensors and read before every connect. A toggle writes the file and stops each sensor's
current `mosquitto_pub` once; the sensor reconnects in the new mode after its random 2–5 s
delay. If ThingsBoard has already closed a session itself (it does when credentials change),
the sensor is not stopped a second time: exactly one reconnect per switch.

**WireGuard design**

| Item | Value |
|---|---|
| endpoints | router loopbacks 10.255.0.1/2/3 ↔ 10.255.0.21, UDP 51820 (outer packets follow OSPF) |
| tunnel addresses | 10.254.0.0/24: r-cloud .1, r-home .2, r-factory .3, r-farm .4 |
| what goes in | policy rules, priority 100 → table 200. Site router: from its 3 VLAN subnets → 10.100.0.0/24 dev wg0. r-cloud: from 10.100.0.0/24 and 10.254.0.0/24 → the 9 VLAN subnets dev wg0; everything coming out of wg0 → 10.100.0.0/24 dev eth3 only |
| what stays outside | OSPF, loopbacks, router-to-router traffic, inter-site traffic |
| source address | zebra route-map `WG-SRC`: OSPF routes to the peer loopbacks get `src <own loopback>` |
| firewall | `iot_wireguard`: UDP 51820 only from the peer loopbacks to the own loopback, loaded before the tunnel exists (WireGuard roaming); cloud-firewall and rate-limit treat wg0 like an ISP link |
| MTU | 1420 (WireGuard default: 1500-byte internet path − 60 bytes IPv4/UDP/WireGuard, room for IPv6); MSS 1380 by the always-on clamping rule |
| keys | `secrets/wireguard/<router>.key` (git-ignored, 600), given to the router via stdin at runtime |
| ICMP | `icmp_errors_use_inbound_ifaddr = 1` while on, so traceroute answers stay in the tunnel |

Why policy routing and not a plain static route: a static /24 loses against any more specific
OSPF route (a rogue /32, demo 05). The rules are checked before the normal table.

### Known limits after Phase 6

- Same-VLAN traffic, ARP spoofing and pings to router addresses: unchanged (Phase 5).
  Same-VLAN traffic and ARP spoofing between sensors are closed in Phase 7 (port-isolation).
- Revocation means removing the certificate from the device in ThingsBoard (or switching the
  device back to a token); ThingsBoard has no revocation list for single X.509 certificates.
  Phase 7: `security/revoke.sh`.
- Certificates expire 2028-12-19; renewal is manual (`scripts/pki/pki.sh renew`, then
  `security/x509.sh refresh`).

## Application layer (built in Phase 7)

Five more toggles (`security/all.sh status application`) and two actions. Four are ThingsBoard
settings made through the REST API; one is on the switches.

| Measure | Where | "On" means |
|---|---|---|
| port-isolation | sw-home, sw-factory, sw-farm | every access port is `isolated` on the Linux bridge: isolated ports cannot talk to each other, only to the trunk (router). Same-VLAN sensor-to-sensor traffic and ARP spoofing between sensors stop |
| tb-customers | ThingsBoard (tenant) | customers `Home`, `Factory`, `Farm`; each owns its site's 6 devices, asset and dashboard; one user per site (`<site>-user@lab.local`, password in `.env`). Overview and `test-sensor-01` stay tenant-only |
| tb-rate-limits | ThingsBoard (tenant profile `Default`) | per device 20 telemetry messages/s and 600/min; tenant 300/s and 12000/min |
| tb-alarms | ThingsBoard (16 device profiles) | 41 alarm rules: "Device offline" (16), 9 thresholds, "Invalid data" (16) |
| login-lockout | ThingsBoard (security settings) | new passwords ≥ 12 characters; an account locks above 5 failed logins in a row (the 6th) |

Actions (not in `state.conf`, used in an incident):
- `security/revoke.sh <device> [restore]`: the device's credentials become an unknown random
  token. ThingsBoard closes the device's open session at once (measured: same second) and
  refuses new logins. Revoked devices are listed in `secrets/revoked.list`, so `x509.sh on` and
  `apply-state.sh` do not give them their certificate back.
- `security/quarantine.sh <device> on|off`: the device's address is dropped (both directions,
  also to the router itself) on its site router and r-cloud, table `iot_quarantine`, priority
  before the other filters; its conntrack entries are deleted; drops are logged.

**Alarm rules:** ThingsBoard 4.3 alarm rules (calculated fields of type alarm on the device
profile), not the old profile alarm rules and not rule-chain nodes. They need no rule-chain
change (4.3's root chain has no device-profile node) and can use the server attribute
`active`, which ThingsBoard sets to false after `inactivityTimeout` (30 s) without data or
keepalive: that is the "Device offline" rule. Thresholds (from the plan, far outside
`sensors/ranges.conf`): temperature > 35, motorTemp > 90, vibration > 7.1, pressure < 3 or > 9,
gas > 50, smoke = 1, tankLevel < 10, ph < 5.5 or > 7.5, power > 4000. "Invalid data" = values
that are physically impossible (humidity > 100, negative flow, …). Every alarm clears itself.
Rules are built from `configs/thingsboard/alarm-rules.json` by `scripts/tb_alarm_rules.py`;
each carries a fingerprint (`additionalInfo.iotLab`), so the script replaces only changed rules
and never touches others.

**Rate limits and the backlog:** a sensor sends 12 messages per minute. After an outage
`sensors/sensor.sh` resends its backlog newest first at most 5 per second next to the live
readings (before Phase 7: all at once). A full backlog (1 hour = 720 readings) then takes
144 s: at most 6/s and 300 + 12 per minute per device, 18 × 6 = 108/s for the tenant, all below
the limits. Newest first, so the dashboards show the latest values first. Alternative
considered: higher limits that let a 720-reading burst through (≥ 720/min per device), which
would also let an attacker send 720 fake readings per minute; pacing keeps the limits tight.
Over the limit ThingsBoard **closes the device's session** (demo 17).

**One session per device:** ThingsBoard keeps one MQTT session per device (default
`max_concurrent_sessions_per_device` = 1): a second login with the same credentials closes the
first. Not changed; it means a stolen credential cannot be used next to the real device
unnoticed (they keep kicking each other off).

### Known limits after Phase 7

- A customer user can read (not change) its own devices' credentials: certificates with x509
  on, tokens with x509 off (`docs/problems.md`).
- "Energy counter going backwards" is not detected (needs a script, `docs/problems.md`);
  negative energy is.
- The lockout can be used to lock an account on purpose (6 wrong guesses); unlock is manual
  (ThingsBoard guide, 7.4).
- Sensors can still ping the routers' own addresses (Phase 5 limit).
- After a redeploy the measures are off until `security/apply-state.sh` runs; a quarantine
  ends with a redeploy (it is an incident response, not a setting).

## Sensor telemetry (built in Phase 4)

Each sensor container runs `sensors/sensor.sh` (started by `configs/sensors/sensor-init.sh`
once eth1 is up):

```
outer loop:  generator (awk, one JSON line every INTERVAL s)  |  mosquitto_pub -l -q 1 -k 30
             mosquitto_pub exits (or is stopped because its connection is gone)
               ->  log exit code, wait random 2-5 s, start again
```

| Setting | Value | Where |
|---|---|---|
| Broker | `10.100.0.10:1883` (ThingsBoard, only through the lab routers) | group `sensor` env in `lab/iot.clab.yml` (`MQTT_HOST`, `MQTT_PORT`) |
| Topic / QoS / keepalive | `v1/devices/me/telemetry`, QoS 1, 30 s | `sensors/sensor.sh` (`MQTT_KEEPALIVE`) |
| Reading interval | 5 s | group env `INTERVAL` |
| Client ID | the device name | `-i $DEVICE_NAME` |
| Identity | access token of the ThingsBoard device (MQTT user name) | `sensors/tokens/<device>.token` (git-ignored, mode 600) bind-mounted read-only to `/run/secrets/token` of that sensor only |
| Message | `{"ts": <ms>, "values": {...}}`, `ts` = time of measurement (sensor clock, whole seconds) | see "Timestamps and backlog" below |
| TLS (Phase 6) | `MQTT_PORT=8883` + `MQTT_CAFILE` (+ `MQTT_CERT`/`MQTT_KEY` for X.509) | env only, no code change |

**Token handling.** `sensor.sh` writes the token (and the TLS options) into a mosquitto_pub
options file, `/tmp/mqtt/mosquitto_pub` (mode 600, read through `XDG_CONFIG_HOME`), instead
of passing `-u <token>` on the command line. On the host, `ps` shows the arguments of every
container process, so a command-line token would be visible to any user of the VM
(`tests/phase4.sh` test 8 checks that no token appears in `ps`). Each sensor gets only its
own token file, not the folder.

**Connections.** One TCP connection per sensor, and every reconnect goes through the outer
loop's random 2-5 s delay:
- mosquitto_pub exits by itself when it cannot connect (for example during a deploy,
  before OSPF has converged); a failed connect to an unreachable broker takes about 1 s.
- A connection that is lost *after* it was up would be re-established by libmosquitto's
  background thread about 1 s after the broker is back, with no random delay, so all
  sensors would reconnect at the same instant (measured in Phase 4, F4). So the generator
  checks the connection once per reading (`netstat`): when the established connection is
  gone it logs "MQTT connection lost" and stops mosquitto_pub.
- A connection that is only silent (link cut, TCP still "established") is kept: TCP
  retransmits, and the waiting readings go out when the path is back (F3a). If it stays
  silent, libmosquitto closes it (measured: after about 55 s) and the rule above applies
  (F3b).
Measured behaviour: Phase 4 doc, test 7.

**Timestamps and backlog** (decided by the user, 2026-12-20). Each message carries the time
it was measured, so a reading that arrives late is stored at the right time. All containers
use the clock of the VM, so their times agree with ThingsBoard's. Each reading is also
appended to `/tmp/sensor.backlog` in the sensor:
- A new mosquitto_pub first resends the backlog, then continues live. Resending is
  harmless: ThingsBoard keeps one value per key and timestamp, so a duplicate overwrites
  itself.
- The backlog is cut to its last 12 readings (1 min) once the connection has been healthy
  for 60 s (same connection, TCP send queue empty), then every 30 s. Upper limit: 720
  readings (1 hour); in a longer outage the oldest are lost.
- Readings continue on schedule while disconnected.
- The backlog is inside the container, so a lab redeploy empties it.
- ThingsBoard replaces a "latest" value only with one that is not older
  (`SQL_TS_UPDATE_BY_LATEST_TIMESTAMP=true`, the default), so a resend cannot turn the
  dashboards back in time. Rule chains and later alarm rules do see resent readings a second
  time (relevant for Phase 7).

**Hooks** (for demos and tests, `docker exec clab-iot-<device> ...`):

| File | Effect |
|---|---|
| `/tmp/inject.json` | the next reading is this file's JSON, e.g. `{"temperature": 35}` (used once, then the file is deleted; the sensor adds the timestamp). Used for out-of-range demos. Write it atomically: `echo '{...}' > /tmp/i && mv /tmp/i /tmp/inject.json` |
| `/tmp/pause` | nothing is sent while the file exists; the MQTT connection stays open (keepalive pings only) |

### Value generators

`sensors/lib.awk` + `sensors/types/<type>.awk` (BusyBox awk, run once per reading, state
kept in `/tmp/sensor.state`). Values follow smooth mean-reverting random walks inside the
normal range; events (door opening, lights switching, irrigation, refills, gusts) are
random with the rates below. The Farm irrigation schedule comes from the clock (6 min of
every 30 min), so moisture, tank level and water flow agree without talking to each other.

| Device | Key(s) | Unit | Normal range | Behaviour |
|---|---|---|---|---|
| home-temperature | temperature | °C | 19–26 | slow drift around 22.5 |
| home-humidity | humidity | %RH | 35–60 | slow drift |
| home-front-door, home-garage-door | open | 0/1 | 0 or 1 | mostly closed; opens about every 10 min for 10–60 s |
| home-lights | on, brightness | 0/1, % | brightness 40–100 when on, 0 when off | switches about 4 times per hour |
| home-power-meter | power, energy | W, kWh | 200–3000; energy only increases | appliances switch on/off; energy = integral of power (starts from hours since 2026-01-01 × 3 kW, so it keeps rising across redeploys) |
| factory-vibration | vibration | mm/s (RMS) | 0.5–4.5 | noisy around 2 |
| factory-motor-temp | motorTemp | °C | 45–80 | slow drift around 62 |
| factory-pressure | pressure | bar | 4–8 | around 6 |
| factory-flow | flow | L/min | 50–150 | around 100 |
| factory-gas-leak | gas | ppm | 0–10 | low background, 1–4 |
| factory-smoke | smoke, obscuration | 0/1, %/m | smoke always 0 (1 only by inject); obscuration < 1 | |
| farm-moisture | moisture | %VWC | 15–45 | falls slowly, rises during irrigation |
| farm-soil-ph | ph | pH | 5.8–7.2 | very slow drift |
| farm-humidity | humidity | %RH | 30–90 | drift |
| farm-wind-speed | windSpeed | m/s | 0–15 | base wind plus decaying gusts |
| farm-tank-level | tankLevel | % | 0–100 | drains (faster while irrigating), refills to 100 once below 25 |
| farm-water-flow | waterFlow | L/min | 0, or 20–40 while irrigating | |

The ranges are the single source in `sensors/ranges.conf` (used by the generators, the
dashboards and `tests/phase4.sh` test 4); devices are listed in `sensors/devices.conf`.

### ThingsBoard objects (created by `scripts/provision_tb.sh`)

- 16 device profiles, one per sensor type (`temperature`, `humidity`, `door`, ...); the same
  type at two sites shares one profile (`humidity`: home-humidity and farm-humidity). No
  alarm rules (Phase 7).
- 18 devices named like the containers, server attributes `site`, `vlan`, `ip`, `mac`,
  `sensorType`, `inactivityTimeout` = 30000 ms (6 missed readings).
- Asset profile `site`, assets `Home`, `Factory`, `Farm`, each with a `Contains` relation
  to its 6 devices.
- Dashboards `IoT lab - Home`, `- Factory`, `- Farm`, `- Overview` from
  `thingsboard/dashboards/*.json` (generated by `build_dashboards.py`).
- No customers yet (Phase 7).

## Tools

- **Debug toolbox:** `nicolaka/netshoot:v0.17` (tcpdump, nc, curl, traceroute, nmap, nping;
  no hping3). Used as a throwaway container joined to a node's network namespace
  (`docker run --rm --network container:clab-iot-<node> ...`), never as a lab node.

## Rules that shape the build (from the security plan)

- Stateful firewalls only on site routers and r-cloud, never on the ISP routers.
- Every firewall toggle flushes connection tracking (`conntrack -F`).
- Sensor traffic must cross the lab routers. No lab node (sensors, switches, routers) has a
  management interface, so nothing in the lab can reach the host or ThingsBoard any other way.
- Sensors keep one persistent MQTT connection each, inside a restart loop with a random
  2–5 s delay (built in Phase 4; see "Sensor telemetry").
- Routers had a management eth0 until Phase 3 and reached the host's published port 8080
  through it (verified in Phase 2). Phase 3 removed it from every lab node; Phase 5's
  "admin UI from management only" then only has to cover the lab path through r-cloud.
- containerlab runs every `linux` node privileged (sensors too), so a sensor can change its
  own IP or MAC. MAC allowlisting must be enforced on the switch, not trusted from the sensor.
