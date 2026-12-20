# Phase 3 — Sites, switches, VLANs, sensor containers

**Status:** done · **Date:** 2026-12-20

## 1. Summary

Each site now has its own LAN. There is one VLAN-aware switch per site, and 6 sensor
containers sit in 3 VLANs on its access ports. An 802.1Q trunk joins the switch to the
site router, which routes between the VLANs with one sub-interface per VLAN
("router-on-a-stick"). The 9 sensor subnets are in OSPF.

All 18 sensors reach their gateway and each other. Sensors in the same VLAN talk directly
(layer 2); sensors in different VLANs go through the router. Every sensor reaches
ThingsBoard at 10.100.0.10 over the lab (ping and an MQTT publish that is read back
through the REST API).

The management back door found in Phase 2 is closed: no lab node (routers, switches,
sensors) has a management interface any more. Nothing is filtered yet (Phase 5), and
sensors send no telemetry of their own yet (Phase 4).

## 2. Plain-language explanation

**Switch and LAN.** A switch connects the devices of one site at layer 2. It forwards
Ethernet frames by MAC address and never looks at IP addresses. Each site switch here is
a container running one Linux **bridge** (`br0`). A bridge is the kernel's built-in
software switch: every port you add to it (eth1 … eth7) behaves like a socket on a
physical switch.

**VLAN (virtual LAN).** VLANs split one switch into several separate switches. Each
frame belongs to a VLAN, given by a number (10, 20 or 30 here). Frames are only
forwarded between ports in the same VLAN. So Home's climate sensors (VLAN 10) cannot
reach the door sensors (VLAN 20) at layer 2 at all. To talk to each other they must go
through a router, and that is where Phase 5 will put the firewall rules.

**VLAN filtering.** A plain Linux bridge forwards everything. With `vlan_filtering 1`
it obeys the VLAN membership of each port, like a managed switch.

**Access port and PVID.** An access port belongs to exactly one VLAN. The sensor plugged
into it knows nothing about VLANs: it sends normal, untagged frames. The switch files
them under the port's **PVID** (port VLAN ID), for example VLAN 20 on eth3. It removes
the tag again (`untagged`) before sending frames out of that port.

**Trunk and 802.1Q tags.** One cable between the switch and the router carries all
three VLANs. To keep them apart, every frame on that cable carries a 4-byte **802.1Q
tag** holding its VLAN number. That port is a **trunk** (`eth7`, VLANs 10, 20 and 30,
tagged).

**VLAN 1.** Switches put every port in VLAN 1 by default, and a forgotten default VLAN
is a classic security hole. Here no port is in VLAN 1: the bridge is created with
`vlan_default_pvid 0`.

**Router-on-a-stick.** The site router has only one physical port toward the switch:
the trunk. Linux creates one **sub-interface** per VLAN on it: `eth2.10`, `eth2.20` and
`eth2.30` (on r-factory, `eth3.x`). Each sub-interface only sees frames tagged with its
VLAN, and holds that VLAN's gateway address (`10.<site>.<vlan>.1`).

A packet from VLAN 10 to VLAN 20 goes up the trunk tagged 10, is routed by the router,
and comes back down the same cable tagged 20. Hence "on a stick".

**FRR and the sub-interfaces.** FRR can configure addresses and OSPF on an interface,
but cannot create a VLAN interface. So a small script
(`configs/frr/common/vlan-subifs.sh`) creates them. containerlab runs it with `exec`
after the links exist. The addresses and OSPF settings live in each router's `frr.conf`,
so `show running-config` documents them, and FRR applies them as soon as the interfaces
appear. The VLAN interfaces are **not** passive yet, because passive OSPF is a Phase 5
security toggle.

**TTL as a hop counter.** Every IP packet carries a TTL (time to live) that each router
lowers by 1. A Linux sensor sends replies with TTL 64. A reply that arrives with TTL 64
came straight through the switch. One that arrives with TTL 63 crossed one router. The
tests use this to prove "same VLAN = direct, different VLAN = routed".

**Fixed MAC addresses.** Every sensor's eth1 has a predictable MAC set in the topology
file: `02:00:0S:VV:00:HH`. Here S = site, VV = VLAN, HH = the last number of the IP; for
example home-lights 10.1.30.11 has `02:00:01:30:00:11`. The leading `02` marks a
"locally administered" address, so it can never clash with a real vendor MAC. The router
trunk ports are fixed too (gateway MAC `02:00:0S:00:00:01`). Phase 5's MAC allowlists
depend on these.

**The management back door, and network-mode none.** By default containerlab gives every
node an extra interface, `eth0`, on its management network (172.20.20.0/24). That network
is connected to the host and has a default route out of the lab.

Phase 2 showed that the routers could use it to reach the host's published ThingsBoard
port 8080 without passing r-cloud. Sensors would inherit the problem through their
gateway (measured below).

Docker's `none` network mode starts a container with only the loopback interface
(`lo`). containerlab still plugs its data links in, so with `network-mode: none` every
lab node now has **only** `lo` and its lab links. Admin access still works, because
`docker exec` and `vtysh` don't use the network at all.

**Sensor containers.** The `eclipse-mosquitto:2` image is used because it already has
`mosquitto_pub` (needed in Phase 4) plus BusyBox `ip`, `ping` and `traceroute`. A start-up
script waits until containerlab plugs in eth1, sets the address and default route, then
idles.

**Local switch image.** The switches need iproute2's `bridge` command, which plain Alpine
lacks. Without a management network they cannot download it at start-up, so it is
baked into a small local image (`iot-lab/switch:1.0`, built from `images/switch/Dockerfile`).

## 3. Changes

| File | Change | What it does |
|---|---|---|
| `images/switch/Dockerfile` | added | Builds `iot-lab/switch:1.0` (Alpine 3.22 + iproute2 6.15.0, 16.8 MB). |
| `configs/switches/vlan-switch.sh` | added | Builds `br0` with VLAN filtering; access ports, trunk and no VLAN 1, from a port map. |
| `configs/switches/sw-{home,factory,farm}.conf` | added | Per-switch port map: eth1–6 → VLAN 10/10/20/20/30/30, eth7 trunk 10/20/30. eth8+ reserved. |
| `configs/sensors/sensor-init.sh` | added | Waits for eth1, sets `SENSOR_IP` and the default route via `SENSOR_GW`, then idles. |
| `configs/frr/common/vlan-subifs.sh` | added | Creates the trunk sub-interfaces (eth2.10 …) on the site routers. |
| `configs/frr/r-{home,factory,farm}/frr.conf` | modified | Trunk description; `ethN.10/20/30` with gateway `10.S.V.1/24`, OSPF area 0 (not passive). |
| `lab/iot.clab.yml` | modified | Groups `router`/`switch`/`sensor`; 3 switches, 18 sensors, 21 new links with fixed MACs; `network-mode: none` on every node. |
| `tests/phase3.sh` | added | Tests 2–11 of the plan. |
| `tests/run_all.sh` | modified | Runs `phase3.sh` last. |
| `tests/phase2.sh` | modified | Test 8 also accepts "Network unreachable"; test 9's ping uses iputils (netshoot); management-gateway fallback. |
| `tests/phase1.sh` | modified | Failover ping uses iputils `ping` from netshoot in the router's namespace (see section 8). |
| `docs/design.md`, `docs/deployment.md`, `docs/thingsboard-guide.md`, `docs/CHANGELOG.md`, `docs/problems.md`, `docs/phases/README.md`, `lab/README.md` | modified | Site LAN design + MAC table, switch image build, Phase 3 deployment section, logs, diagram. |
| `docs/phases/phase-03-sites.md` | added | This record. |

## 4. Commands run

```bash
cd ~/iot-network-lab
tests/run_all.sh                                   # baseline: base 4, P0 28, P1 28, P2 64 - all PASS
# Can a container create VLAN interfaces? (8021q was not loaded; the kernel autoloaded it)
docker run --rm --cap-add NET_ADMIN nicolaka/netshoot:v0.17 ip link add link eth0 name eth0.10 type vlan id 10
lsmod | grep 8021q
# Tools in the sensor image
docker run --rm --entrypoint sh eclipse-mosquitto:2 -c 'command -v ip ping traceroute nc mosquitto_pub'
# Switch image
docker build -t iot-lab/switch:1.0 images/switch
# Stage A: sites added, routers still WITH management (to measure the back door "before")
containerlab destroy -t lab/iot.clab.yml --cleanup && containerlab deploy -t lab/iot.clab.yml
lab/attach-thingsboard.sh
docker logs clab-iot-sw-home; docker exec clab-iot-r-isp1 vtysh -c "show ip route ospf"
docker run --rm --network container:clab-iot-r-home --cap-add NET_RAW nicolaka/netshoot:v0.17 tcpdump -i eth0 -nn net 10.1.0.0/16
docker run --rm --network container:clab-iot-<node> nicolaka/netshoot:v0.17 nc -zv -w 3 172.20.20.1 8080   # + ping, + <TAILSCALE_IP>
# Stage B: routers on network-mode none too
containerlab destroy -t lab/iot.clab.yml --cleanup && containerlab deploy -t lab/iot.clab.yml
lab/attach-thingsboard.sh
# (same probes again)
tests/phase3.sh                                    # 43/43 (first version)
tests/run_all.sh                                   # 1st: P1 F1 + P2 test 9 failed (ping artefact, section 8)
docker exec clab-iot-r-factory ping -i 0.2 -I 10.255.0.2 10.255.0.21   # with L2 down: BusyBox ping exits
tests/run_all.sh                                   # after the fix: base 4, P0 28, P1 28, P2 64, P3 44 - all PASS
containerlab graph -t lab/iot.clab.yml --mermaid   # topology view: lab/clab-iot/graph/iot.clab.mermaid
```

## 5. Test results

Final `tests/run_all.sh`: **base 4/4 · Phase 0 28/28 · Phase 1 28/28 · Phase 2 64/64 · Phase 3 44/44 — all PASS**.
(The first full run failed two router-sourced failover measurements; this was a test artefact, fixed. See section 8.)

| # | Test | Expected | Actual | Result |
|---|---|---|---|---|
| 1 | Earlier phases | all pass | base 4/4, P0 28/28, P1 28/28 (F1/F2 link down 0.0 s, silent 3.8 s), P2 64/64 (failover 0.0 s); tests adjusted, see section 8 | PASS |
| 2 | Nodes, no management | 3 switches + 18 sensors running; no lab node has a management interface | 3/3, 18/18; all 27 nodes Docker mode `none`, only `lo` + data interfaces; no router has a default route | PASS |
| 3 | Switch VLAN tables | access ports untagged in one VLAN, trunk 10/20/30 tagged, no VLAN 1 | all 3 switches: `eth1:10PU eth2:10PU eth3:20PU eth4:20PU eth5:30PU eth6:30PU eth7:10,20,30` (P = PVID, U = untagged) | PASS |
| 4 | Gateways | every sensor pings its gateway | 18/18 | PASS |
| 5 | Same VLAN | direct, reply TTL 64 | 9/9 pairs TTL 64 | PASS |
| 6 | Different VLANs | routed, reply TTL 63 | 9/9 (10→20, 20→30, 30→10 per site) TTL 63 | PASS |
| 7 | To ThingsBoard | ping 10.100.0.10; MQTT publish read back | 18/18 ping; 18/18 publishes accepted; 18/18 values read back via REST | PASS |
| 8 | Paths | gateway → ISP → r-cloud → ThingsBoard per OSPF costs | home-temperature `10.1.10.1 10.0.0.2 10.0.0.22 10.100.0.10`; factory-vibration `10.2.10.1 10.0.0.6 10.0.0.22 10.100.0.10`; farm-moisture `10.3.10.1 10.0.0.14 10.0.0.26 10.100.0.10` | PASS |
| 9 | Back door closed | from a sensor and every router: 172.20.20.1, Tailscale IP, :8080 unreachable | management network `clab` no longer exists; all probes unreachable (details below); test 7 still passes | PASS |
| 10 | Failover with sensors | L2 down: via ISP 2 within seconds; back after restore | `10.2.10.1 10.0.0.10 10.0.0.26 10.100.0.10`, back to `… 10.0.0.6 …`; outage **0.2 s** | PASS |
| 11 | Resources | recorded | below | PASS |

### Test 9: the back door before and after (presentation talking point)

Probes from inside each node's network namespace (netshoot), to the containerlab
management gateway (the host, 172.20.20.1), the host's Tailscale IP, and port 8080 on
both (ThingsBoard's published UI).

**Before** (Phase 2 state plus the new sites: routers still had management eth0, sensors none):

| From | ping 172.20.20.1 | 172.20.20.1:8080 | ping `<TAILSCALE_IP>` | `<TAILSCALE_IP>`:8080 |
|---|---|---|---|---|
| each of the 6 routers | 2/2 replies | **connected** | 2/2 replies | **connected** |
| home-temperature (sensor) | 0/2 | timed out | 0/2 | timed out |

The sensor result looks safe but is not. While it probed, a capture on **r-home's
management eth0** recorded 25 packets from 10.1.10.11 leaving the lab toward the host:

```
IP 10.1.10.11 > 172.20.20.1: ICMP echo request
IP 10.1.10.11.60978 > 172.20.20.1.8080: Flags [S]      <- SYN out of the lab via the management network
IP 10.1.10.11.60978 > 172.18.0.3.8080:  Flags [R]      <- sensor resets an answer it did not expect
```

The sensor's SYN went sensor → r-home → r-home's default route (`via 172.20.20.1 dev
eth0`) → host. Docker translated it to ThingsBoard's private address (172.18.0.3:8080).
**The packet reached ThingsBoard without ever passing r-cloud.**

ThingsBoard answered through its lab route (10.0.0.0/8 via r-cloud). The answer came from
172.18.0.3 instead of 172.20.20.1, so the sensor rejected it. The connection failed only
because the return path was asymmetric, which is luck, not protection.

**After** (every lab node on `network-mode: none`):

| From | ping 172.20.20.1 | 172.20.20.1:8080 | ping `<TAILSCALE_IP>` | `<TAILSCALE_IP>`:8080 |
|---|---|---|---|---|
| each of the 6 routers | Network unreachable | Network unreachable | Network unreachable | Network unreachable |
| home-temperature (sensor) | 0/2, +2 errors (ICMP unreachable from r-home) | Network unreachable | 0/2 (+2 errors when probed alone) | timed out |

No router has any route out of the lab, so the packets are dropped at the first router.
The sensor's two "timed out" results are the same drop: r-home returns "network
unreachable", but Linux rate-limits ICMP error messages (`icmp_ratelimit` 1000 ms). After
a burst of probes some of those errors are suppressed, so the client just waits. Probed
on its own after a pause, the same ping shows `+2 errors`. ThingsBoard stays reachable
the intended way (test 7).

### Resources (test 11)

| State | used | available | Notes |
|---|---|---|---|
| Phase 0 baseline (ThingsBoard only) | 1.6 GiB | 2.2 GiB | |
| Phase 1 (6 routers) | 1.8 GiB | 2.0 GiB | |
| Phase 2 (6 routers + ThingsBoard attached) | 1.7 GiB | 2.1 GiB | |
| **Phase 3 (27 lab nodes)** | **1.9 GiB** | **1.9 GiB** | +21 containers |

```
               total        used        free      shared  buff/cache   available
Mem:           3.8Gi       1.9Gi       135Mi       110Mi       2.2Gi       1.9Gi
each sensor   ~0.55 MiB  (18 x; idle BusyBox sleep)
each switch   ~0.59 MiB  (3 x)
each router   ~19 MiB    (6 x, FRR)
thingsboard            923.8 MiB      thingsboard-postgres-1  187.9 MiB
```

The 21 new containers add only about 12 MiB of process memory between them; `used` went up about 0.2 GiB. Most of that
is kernel memory for the extra network namespaces, veth pairs and containers, not the
containers' own processes. ThingsBoard is still the big consumer.

### Topology view

`containerlab graph -t lab/iot.clab.yml --mermaid` lists all 29 links, including
`sw-home---r-home` and `sw-home---home-temperature` …; switches and sensors appear.
The diagram in `lab/README.md` is updated.

## 6. How to check it yourself

```bash
ssh <VM_USER>@<VM_IP>
cd ~/iot-network-lab
docker exec clab-iot-sw-home bridge vlan show                   # access ports + trunk
docker logs clab-iot-sw-home                                      # what the switch script did
docker exec clab-iot-r-home vtysh -c "show interface brief"       # eth2.10/20/30 with gateways
docker exec clab-iot-r-home vtysh -c "show running-config"        # gateway addresses in FRR
docker exec clab-iot-home-lights ip addr show eth1                # 10.1.30.11, MAC 02:00:01:30:00:11
docker exec clab-iot-home-lights ping -c 2 10.1.30.12             # same VLAN: ttl=64
docker exec clab-iot-home-lights ping -c 2 10.1.10.11             # other VLAN: ttl=63
docker exec clab-iot-home-lights traceroute -n 10.100.0.10        # 10.1.30.1, 10.0.0.2, 10.0.0.22, 10.100.0.10
docker exec clab-iot-r-home ls /sys/class/net                     # no eth0
docker exec clab-iot-r-home ping -c 1 172.20.20.1                 # Network unreachable
# Watch tagged frames on a trunk (VLAN tags visible with -e):
docker run --rm --network container:clab-iot-r-home --cap-add NET_RAW nicolaka/netshoot:v0.17 tcpdump -i eth2 -e -nn -c 6 icmp
tests/phase3.sh                                                   # ~2 min
tests/run_all.sh
```

## 7. How to undo it

```bash
cd ~/iot-network-lab
git revert <Phase 3 commits>                       # git log --oneline: the ones starting "Phase 3:"
containerlab destroy -t lab/iot.clab.yml --cleanup
containerlab deploy  -t lab/iot.clab.yml && lab/attach-thingsboard.sh   # Phase 2 lab
docker image rm iot-lab/switch:1.0                 # optional
```

To give the routers their management interface back without reverting everything, remove
`network-mode: none` from the `router` group in `lab/iot.clab.yml` and redeploy. That
reopens the back door.

## 8. Problems and open issues

- **Phase 2 test adjusted:** `tests/phase2.sh` test 8 expected `ping` to the PostgreSQL
  Docker IP to send packets and get no reply. With no management route, the router now
  refuses at once ("Network unreachable"). Both count as "not reachable". The INFO probes
  of the management path now all fail, as intended.
- **Failover tests showed 17–27 s outages (measurement artefact, fixed).** The first full
  run with the new lab failed Phase 1 F1 (link down, 27.0 s) and Phase 2 test 9 (17.0 s).
  The sensor-sourced failover in the same run (Phase 3 test 10) measured 0.2 s.

  Both failing tests ping from the router itself with BusyBox `ping`. In the split second
  between the kernel dropping the route via the dead link and OSPF installing the new
  one, the router (now without a default route) has no route at all. `sendto` fails, and
  BusyBox ping **exits** on a send error. The "outage" was the rest of the ping run.

  The tests now use iputils `ping` from netshoot in the router's namespace, which carries
  on through a send error. A manual check with L2 down for 4 s showed BusyBox ping dying
  after 10 replies while iputils got 40/40. The real rerouting gap is shorter than one
  0.2 s ping interval.
- **The `clab` management network is empty, and sometimes absent.** `containerlab deploy`
  still creates the Docker network `clab` (172.20.20.0/24), but no lab node is attached to
  it. The base smoke-test lab uses the same network, and its `destroy` removes it, so
  during a `tests/run_all.sh` run it does not exist (`docker network ls`: bridge, host,
  none, thingsboard_default). The tests fall back to its default gateway 172.20.20.1 for
  the back-door probes. Test 9 passes if the network is absent **or** has no containers
  attached (seen after the reboot recovery on 2026-12-20).
- **Harmless deploy messages:** containerlab prints "failed to disable TX checksum offload
  for eth0" for every node. That is expected, because with `network-mode: none` there is
  no eth0. Logged in `problems.md`.
- **Kernel module:** VLAN sub-interfaces need the `8021q` module. It was not loaded, and
  the kernel autoloaded it the first time a container created a VLAN interface. No sudo
  needed; it autoloads again after a reboot.
- **Open (Phase 5): every lab node runs privileged.** containerlab starts `linux` nodes
  with `--privileged`, sensors included, so a sensor could change its own IP or MAC
  address. That helps the Phase 5 rogue-device and spoofing demos, but the MAC allowlists
  must be enforced on the switch, not trusted from the sensor.
- **Open (Phase 5): no filtering yet.** Inter-VLAN and inter-site traffic is allowed (test
  6), and VLAN interfaces send OSPF hellos to the sensors (not passive). Both are Phase 5
  toggles.
- **Restarts:** as before, a restarted node loses its links. After a VM reboot: ThingsBoard
  → `containerlab deploy -t lab/iot.clab.yml --reconfigure` → `lab/attach-thingsboard.sh`.
  The switch image must exist locally (`docker build -t iot-lab/switch:1.0 images/switch`).
