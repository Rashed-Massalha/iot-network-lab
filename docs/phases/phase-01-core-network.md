# Phase 1 — Core routed network

**Status:** done · **Date:** 2026-12-20

## 1. Summary

Phase 1 built the backbone of the lab: 6 FRR routers (3 site routers, 2 ISP routers and
the cloud router) joined by 7 point-to-point links, running OSPF in area 0 with fast
timers. Every router reaches every other router's loopback, normal traffic follows the
planned costs, and both failover tests reroute in 0.2 s when a link goes down and in
about 3.4 s when a link silently stops passing traffic. One design change was needed:
the backup link L5 costs 25 instead of 100 (section 8).

## 2. Plain-language explanation

**What a router does here.** A router connects separate networks and forwards packets
between them, choosing the next hop from its *routing table*. Each router in this lab is
a Linux container running **FRR** (Free Range Routing), open-source routing software. FRR
is split into small programs ("daemons"): `zebra` manages interfaces, addresses and the
kernel routing table, `ospfd` speaks OSPF. Which daemons start is set in each router's
`daemons` file; we enable only `ospfd` (zebra, mgmtd and staticd always run).
`vtysh` is FRR's command shell, with Cisco-like commands such as `show ip route`.

**How the lab is wired.** containerlab reads `lab/iot.clab.yml` and starts one container
per node. Each line under `links:` creates a *veth pair* — a virtual cable with one end in
each container — so `r-home:eth1 <-> r-isp1:eth1` is a cable between `eth1` of both
routers. Interface numbers are fixed by the design because later phases plug switches and
ThingsBoard into specific interfaces (r-home eth2, r-factory eth3, r-farm eth2, r-cloud eth3).

**Management network (eth0).** containerlab also gives every node an `eth0` on its own
Docker network (172.20.20.0/24) so we can manage it. OSPF is *not* enabled on eth0, so it
never carries lab traffic. Sensors and switches will get no eth0 at all (Phase 3), so they
can only use the lab routers.

**Why /30 subnets on links.** A link between two routers needs exactly two addresses. A
/30 has four: network, 2 usable, broadcast — the smallest normal subnet with 2 hosts. So
`10.0.0.0/24` is cut into /30 blocks: L1 is 10.0.0.0/30 (r-home .1, r-isp1 .2), L2 is
10.0.0.4/30, and so on.

**Loopbacks.** A loopback is a virtual interface that is always up, as long as the router
is. Giving each router a /32 address on it (`10.255.0.X`) creates a stable "name" for the
router that does not depend on any single cable. It is also used as the OSPF *router ID*,
and the tests ping and traceroute between loopbacks so they test the whole routed path.

**OSPF.** Open Shortest Path First is a *link-state* routing protocol. Each router:
1. finds neighbours by sending *hello* packets on its OSPF interfaces;
2. forms an *adjacency* with each neighbour and exchanges a description of its own links
   and their costs (*LSAs*), until all routers hold the same map of the network
   (state **Full** = map in sync with that neighbour);
3. runs the shortest-path algorithm (*SPF*, Dijkstra) on that map and installs the
   cheapest route to every network.

When a link breaks, the two routers next to it update their LSAs, the change floods to
everyone, every router reruns SPF, and traffic moves to the next-cheapest path.

- **Area 0** is the *backbone* area. Larger networks split OSPF into areas; one area is
  plenty here.
- **Cost** is the number OSPF adds up along a path; lower wins. We set it per link so the
  paths are predictable: Home → ISP 1, Farm → ISP 2, Factory prefers ISP 1 (20 vs 30).
- **Point-to-point network type**: on a link with exactly two routers OSPF can skip
  electing a "designated router", so adjacencies form faster.
- **Timers**: hellos every 1 s; a neighbour is declared dead after 4 s without hellos
  (defaults are 10 s / 40 s). Fast timers matter for Phase 4: sensors keep an MQTT
  connection open, and a reroute must finish well before the MQTT keepalive runs out.
- **Passive loopback**: OSPF advertises the loopback but sends no hellos on it.

**Two kinds of link failure.** The tests break links in two ways:
- *link down* — the interface is switched off (`ip link set eth1 down`). Both ends see
  the cable disappear immediately, so OSPF reacts at once (measured 0.2 s).
- *silent* — the link stays up but drops every packet (`tc netem loss 100%`), like a
  broken device in the middle of an ISP. Only the missing hellos reveal it, so recovery
  takes about the dead interval (measured 3.4 s). This is the case the fast timers are for.

**The L5 cost change (design fix).** Factory is connected to both ISPs, so OSPF also sees
a path from ISP 1 to ISP 2 *through Factory* (L2 + L3 = 10 + 20 = 30). With the backup
link L5 at 100, losing L6 made Home's traffic go Home → ISP 1 → **Factory** → ISP 2 →
cloud (50) instead of over L5 (120). That turns a customer site into transit for other
sites, and from Phase 5 that traffic would hit Factory's firewall. Lowering L5 to 25 makes
the backup path cheaper (45) while it still loses every comparison in normal operation.

## 3. Changes

| File | Change | What it does |
|---|---|---|
| `lab/iot.clab.yml` | added | Lab `iot`: 6 FRR 10.7.1 routers, links L1–L7, bind-mounted configs, graph labels. |
| `lab/README.md` | added | Labelled topology diagram, lab commands, how to view the graph. |
| `configs/frr/<router>/frr.conf` (×6) | added | Loopback, link addresses, OSPF area 0, p2p, hello 1 / dead 4, costs, router ID. |
| `configs/frr/<router>/daemons` (×6) | added | FRR 10.7.1 default with `ospfd=yes`. |
| `configs/frr/<router>/vtysh.conf` (×6) | added | `service integrated-vtysh-config` (one config file per router). |
| `configs/frr/r-isp1/frr.conf`, `configs/frr/r-isp2/frr.conf` | modified | L5 (eth3) cost 100 → 25. |
| `tests/phase1.sh` | added | 6 test groups incl. F1/F2 in two failure modes with outage measurement. |
| `docs/design.md` | modified | L5 cost 25 and the reason. |
| `docs/phases/phase-01-core-network.md` | added | This record. |
| `docs/phases/README.md`, `docs/CHANGELOG.md`, `docs/deployment.md`, `docs/problems.md`, `docs/thingsboard-guide.md` | modified | Phase status, entry, deploy steps, F2 problem, ThingsBoard log. |

## 4. Commands run

```bash
cd ~/iot-network-lab
docker run --rm --entrypoint cat quay.io/frrouting/frr:10.7.1 /etc/frr/daemons   # default daemons file
# configs/frr/* and lab/iot.clab.yml written, then:
containerlab deploy -t lab/iot.clab.yml
docker exec clab-iot-r-isp1 vtysh -c "show ip ospf neighbor"        # (all 6 routers)
docker exec clab-iot-r-isp1 tc qdisc add dev eth3 root netem loss 100%   # check netem works
docker exec clab-iot-r-isp1 tc qdisc del dev eth3 root
tests/phase1.sh                    # run 1: 25/28 (F2 path x2 = design, 1 test timing bug)
tests/phase1.sh                    # run 2 after test fix: 26/28 (F2 path x2)
# decision: L5 cost 100 -> 25 in configs/frr/r-isp1/frr.conf and r-isp2/frr.conf
containerlab destroy -t lab/iot.clab.yml --cleanup
containerlab deploy  -t lab/iot.clab.yml
docker exec clab-iot-r-isp1 vtysh -c "show ip ospf interface eth3"   # Cost: 25
tests/run_all.sh                   # base 4/4, phase0 28/28, phase1 28/28
# manual extra check: L7 down -> Farm goes 10.0.0.14 -> 10.0.0.17 (L5) -> cloud
docker exec clab-iot-r-isp2 ip link set eth4 down
docker exec clab-iot-r-farm traceroute -n -q 1 -w 1 -s 10.255.0.3 10.255.0.21
docker exec clab-iot-r-isp2 ip link set eth4 up
free -h; docker stats --no-stream
containerlab graph -t lab/iot.clab.yml --mermaid
```

## 5. Test results

`tests/run_all.sh` (final run): **base 4/4 · Phase 0 28/28 · Phase 1 28/28 — all PASS**.

| # | Test | Expected | Actual | Result |
|---|---|---|---|---|
| 1 | 6 router containers running | running ×6 | running ×6 | PASS |
| 2 | OSPF neighbours FULL | r-home 1, r-factory 2, r-farm 1, r-isp1 4, r-isp2 4, r-cloud 2 | same | PASS |
| 3 | Loopback ↔ loopback, sourced from own loopback | 30/30 pairs | 30/30 | PASS |
| 4a | Home → cloud | 10.0.0.2 → 10.255.0.21 | same | PASS |
| 4b | Factory → cloud (ISP 1, cost 20 < 30) | 10.0.0.6 → 10.255.0.21 | same | PASS |
| 4c | Farm → cloud | 10.0.0.14 → 10.255.0.21 | same | PASS |
| 5 | F1 link down: L2 fails | via ISP 2 (10.0.0.10), back to ISP 1 after; outage ≤ ~4 s | rerouted, returned; **0.2 s** | PASS |
| 5 | F1 silent: L2 drops everything | same | rerouted, returned; **3.4 s** | PASS |
| 6 | F2 link down: L6 fails | Home via L5 (10.0.0.2 → 10.0.0.18), back after; outage ≤ ~4 s | rerouted, returned; **0.2 s** | PASS |
| 6 | F2 silent: L6 drops everything | same | rerouted, returned; **3.4 s** | PASS |
| — | Extra (manual): L7 down | Farm via L5 (10.0.0.14 → 10.0.0.17) | same; back to normal after | PASS |
| — | Base + Phase 0 suites | all pass | 4/4, 28/28 | PASS |

Before the L5 fix, test 6 failed: Home went `10.0.0.2 10.0.0.5 10.0.0.10` (through r-factory).

### Failover times

Ping every 0.2 s from the site router's loopback to r-cloud's loopback; outage = longest
run of lost replies × 0.2 s (so ±0.2 s).

| Test | Link down | Silent (dead timer) |
|---|---|---|
| F1: L2 fails, Factory → ISP 2 | 0.2 s (1 of 150 lost) | 3.4 s (17 of 150 lost) |
| F2: L6 fails, Home → L5 backup | 0.2 s (1 of 150 lost) | 3.4 s (17 of 150 lost) |

In the final run no packets were lost when the links came back (one loss run per test).
In an earlier run, F2 silent lost one extra ping on restore (runs "18 1", 3.6 s).

### Resources

| | used | available |
|---|---|---|
| Before the lab (Phase 0 baseline) | 1.6 GiB | 2.2 GiB |
| Lab running (6 routers) | 1.8 GiB | 2.0 GiB |

```
NAME                           CPU %     MEM USAGE
clab-iot-r-farm                0.02%     18.73MiB
clab-iot-r-factory             0.03%     19.38MiB
clab-iot-r-isp1                0.04%     19.41MiB
clab-iot-r-isp2                0.04%     18.93MiB
clab-iot-r-home                0.02%     25.98MiB
clab-iot-r-cloud               0.03%     18.8MiB
thingsboard-thingsboard-ce-1   1.11%     1.012GiB
thingsboard-postgres-1         0.00%     180.7MiB
```

Six routers cost about 120 MiB; ThingsBoard + PostgreSQL remain the big users.

## 6. How to check it yourself

```bash
ssh <VM_USER>@<VM_IP>
cd ~/iot-network-lab
containerlab inspect -t lab/iot.clab.yml              # 6 routers running
docker exec clab-iot-r-isp1 vtysh -c "show ip ospf neighbor"   # 4 neighbours, all Full/-
docker exec clab-iot-r-home vtysh -c "show ip route ospf"      # routes learned by OSPF
docker exec clab-iot-r-factory traceroute -n -s 10.255.0.2 10.255.0.21   # via 10.0.0.6 (ISP 1)

# Watch a failover yourself: in one terminal
docker exec clab-iot-r-home ping -i 0.2 -I 10.255.0.1 10.255.0.21
# in another: break L6, look at the path, repair it
docker exec clab-iot-r-isp1 ip link set eth4 down
docker exec clab-iot-r-home traceroute -n -s 10.255.0.1 10.255.0.21   # via 10.0.0.18 (L5)
docker exec clab-iot-r-isp1 ip link set eth4 up

tests/phase1.sh            # full suite (~3 min)
tests/run_all.sh           # every phase
```

Topology graph: see `lab/README.md` ("Viewing the topology graph") — browser view through
an SSH tunnel, the VS Code Containerlab extension, or the Mermaid diagram.

## 7. How to undo it

```bash
containerlab destroy -t lab/iot.clab.yml --cleanup    # removes the 6 routers and links
```

To remove the phase from the repo: `git revert` the Phase 1 commits (`git log --oneline`;
they start with "Phase 1:"). To go back to the original L5 cost only, set `ip ospf cost 100`
on `interface eth3` in `configs/frr/r-isp1/frr.conf` and `r-isp2/frr.conf` and redeploy
(F2 then goes through Factory again). ThingsBoard is not affected by this phase.

## 8. Problems and open issues

- **F2 routed through Factory (fixed by design change).** With L5 at 100, OSPF sent Home
  through r-factory when L6 failed. Decided with the user: L5 cost → 25. Details in
  `docs/problems.md`.
- **Test timing bug (fixed).** The test checked the restored path after a fixed 2 s; SPF
  back-off can delay the switch back. It now polls for up to 15 s.
- **Plan correction:** the Phase 1 prompt expected 3 OSPF neighbours on r-isp1 and r-isp2;
  each has 4 links, so 4 is correct (7 links = 14 adjacency ends = 1+2+1+4+4+2).
- **Harmless log noise:** zebra logs `failed to retrieve link settings` and
  `generic-netlink-cmd … Not supported` at start-up. These are ethtool/netlink queries a
  veth inside a container cannot answer; routing is unaffected.
- **Open (Phase 5):** the FRR image has no `iptables`, `nft` or `conntrack`; the firewalls
  on r-home, r-factory, r-farm and r-cloud need them.
- **Open (Phase 2):** r-cloud eth3 is reserved for the cloud subnet 10.100.0.0/24; it is
  not yet in OSPF.
- **Open:** management network: routers keep their eth0 for now, as the plan says.
