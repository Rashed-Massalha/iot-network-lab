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

Per site: switch `sw-<site>` (Linux bridge `br0`, VLAN filtering, image `iot-lab/switch:1.0`),
6 sensors, router-on-a-stick on the site router.

| Switch port | Role | VLAN |
|---|---|---|
| eth1, eth2 | access (untagged, PVID) | 10 |
| eth3, eth4 | access (untagged, PVID) | 20 |
| eth5, eth6 | access (untagged, PVID) | 30 |
| eth7 | trunk to the site router (802.1Q tagged) | 10, 20, 30 |
| eth8+ | reserved: spare ports for the dead-VLAN / rogue-device demos (Phase 5) | — |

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
  2–5 s delay.
- Routers had a management eth0 until Phase 3 and reached the host's published port 8080
  through it (verified in Phase 2). Phase 3 removed it from every lab node; Phase 5's
  "admin UI from management only" then only has to cover the lab path through r-cloud.
- containerlab runs every `linux` node privileged (sensors too), so a sensor can change its
  own IP or MAC. MAC allowlisting must be enforced on the switch, not trusted from the sensor.
