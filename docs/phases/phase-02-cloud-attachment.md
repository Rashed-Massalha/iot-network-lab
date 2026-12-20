# Phase 2 — Cloud attachment (ThingsBoard inside the lab)

**Status:** done · **Date:** 2026-12-20

## 1. Summary

ThingsBoard now has a second network interface inside the lab, 10.100.0.10/24 behind
r-cloud, and every router learns the cloud subnet through OSPF. MQTT from any site router
reaches ThingsBoard only by crossing r-isp1/r-isp2 and r-cloud (proved with a packet
capture), PostgreSQL stays unreachable from the lab, and the old host access (port 8080,
127.0.0.1:1883) keeps working. An idempotent script, `lab/attach-thingsboard.sh`,
restores the link after ThingsBoard restarts.

## 2. Plain-language explanation

**Two networks, one container.** ThingsBoard runs in Docker Compose together with
PostgreSQL. Compose puts both on a private Docker network (`thingsboard_default`,
172.18.0.0/16); that is how ThingsBoard reaches the database and how the host's published
port 8080 reaches ThingsBoard. Phase 2 does not change any of that. It adds a *second*
interface, `eth1`, that is cabled into the lab like any router port. So ThingsBoard now has:

| Interface | Network | Used for |
|---|---|---|
| eth0 | Docker network 172.18.0.0/16 (default route) | PostgreSQL, the host's port 8080, 127.0.0.1:1883 for the scripts |
| eth1 | lab cloud subnet 10.100.0.0/24 | everything coming from the lab (sensors from Phase 4) |

**Network namespace.** Every container has its own *network namespace*: its own set of
interfaces, addresses and routes, invisible to other containers. "Joining" a namespace
(`docker run --network container:<name>`) means a second container shares the first one's
network view: it sees the same interfaces and can change them if allowed. We use this for
the helper and debug containers below.

**ext-container.** A containerlab node of kind `ext-container` is a container that already
exists and is *not* managed by containerlab: containerlab only plugs the listed links into
it. It does not create, stop or delete it, and gives it no management interface. This lets
the Compose-managed ThingsBoard join the lab without being rebuilt. Verified: deploying
and destroying the lab left ThingsBoard running with the same container ID and start time.
That is also why the container needed a fixed name (`container_name: thingsboard`): the lab
file refers to it by name.

**veth pairs and restarts.** A lab link is a *veth pair*, a virtual cable whose two ends
live in two namespaces. When a container stops, its namespace is destroyed, and both ends
of every cable plugged into it disappear. So after `docker restart thingsboard` (or a VM
reboot, or `docker compose up -d` recreating it) ThingsBoard's eth1 *and* r-cloud's eth3
are gone. `lab/attach-thingsboard.sh` puts them back.

**Why a helper container sets the address.** Giving eth1 an address and a route needs the
`ip` tool and the NET_ADMIN capability (permission to change network settings). The
tb-node image has no `ip` tool and runs as a non-root user (uid 799), so option (a) from the
plan — `cap_add: NET_ADMIN` on ThingsBoard — would not work without changing the image.
Option (b) is used: a short-lived `nicolaka/netshoot` container joins ThingsBoard's
namespace with NET_ADMIN, runs `ip addr add` / `ip route replace`, and exits. ThingsBoard
itself keeps the default (unprivileged) settings.

**One route, not a new default route.** ThingsBoard gets exactly one extra route:
`10.0.0.0/8 via 10.100.0.1`. Every lab address (site VLANs 10.1–3.x.x, router links
10.0.0.x, loopbacks 10.255.0.x) is inside 10.0.0.0/8, so replies to the lab go back through
r-cloud. Everything else (the database, the host) still uses the default route on eth0.
Before choosing this, every Docker network on the host was checked: 172.17.0.0/16
(docker0), 172.18.0.0/16 (ThingsBoard), 172.20.20.0/24 (containerlab management), host
LAN 192.168.122.0/24, Tailscale `<TAILSCALE_IP>`/32 — none overlap 10.0.0.0/8.

**Passive interface.** r-cloud's eth3 is in OSPF area 0, so r-cloud advertises
10.100.0.0/24 to every router, but it is *passive*: OSPF sends no hello packets on it.
There is no router behind it to talk to, and hellos would only tell anything on that
subnet about the routing protocol. Verified with tcpdump: 0 OSPF packets in 5 s on eth3.

**Debug toolbox.** `nicolaka/netshoot:v0.17` is a container full of network tools
(tcpdump, nc, curl, traceroute, nmap, nping, ip). It is never a lab node; it is started
for one command inside a router's namespace and removed:
`docker run --rm --network container:clab-iot-r-cloud --cap-add NET_RAW nicolaka/netshoot:v0.17 tcpdump -i eth3`.

## 3. Changes

| File | Change | What it does |
|---|---|---|
| `thingsboard/docker-compose.yml` | modified | `container_name: thingsboard` (stable name for the lab file). No new privileges, no new ports. |
| `configs/frr/r-cloud/frr.conf` | modified | `interface eth3`: 10.100.0.1/24, OSPF area 0, passive. |
| `lab/iot.clab.yml` | modified | `thingsboard` node (kind `ext-container`) and link `r-cloud:eth3 <-> thingsboard:eth1`; start-order notes. |
| `lab/attach-thingsboard.sh` | added | Idempotent: recreates the veth if missing, sets 10.100.0.10/24 and the 10.0.0.0/8 route inside ThingsBoard via netshoot, checks r-cloud → ThingsBoard. |
| `lab/README.md` | modified | Diagram with the cloud subnet; deploy + attach commands. |
| `tests/phase2.sh` | added | Tests 2–11 of the plan. |
| `tests/run_all.sh` | modified | Runs `phase2.sh` after `phase1.sh`. |
| `docs/design.md`, `docs/deployment.md`, `docs/thingsboard-guide.md`, `docs/CHANGELOG.md`, `docs/problems.md`, `docs/phases/README.md` | modified | Cloud attachment design, start order and recovery, pinned netshoot, guide section, logs. |
| `docs/phases/phase-02-cloud-attachment.md` | added | This record. |

## 4. Commands run

```bash
cd ~/iot-network-lab
# Overlap check
for n in $(docker network ls -q); do docker network inspect -f '{{.Name}} {{range .IPAM.Config}}{{.Subnet}} {{end}}' $n; done
ip -4 route; ip -4 -br addr
# Is there an ip tool in tb-node? (no; runs as uid 799)
docker exec thingsboard-thingsboard-ce-1 sh -c 'command -v ip; id'
# Debug toolbox
docker pull nicolaka/netshoot:v0.17
# Data fingerprint before/after recreating ThingsBoard (hashes only, no secrets shown)
docker exec thingsboard-postgres-1 psql -U postgres -d thingsboard -tAc "select count(*) from device"
docker exec thingsboard-postgres-1 psql -U postgres -d thingsboard -tAc "select md5(string_agg(credentials_id, chr(44) order by id)) from device_credentials"
docker exec thingsboard-postgres-1 psql -U postgres -d thingsboard -tAc "select md5(string_agg(password, chr(44) order by id)) from user_credentials"
cd thingsboard && docker compose up -d && cd ..      # recreates the service as "thingsboard"
tests/phase0.sh; scripts/test_telemetry.sh 24.5
# Lab with the ext-container node
containerlab destroy -t lab/iot.clab.yml --cleanup
containerlab deploy  -t lab/iot.clab.yml
lab/attach-thingsboard.sh; lab/attach-thingsboard.sh         # 2nd run: all "already present"
# Destroy must not touch ThingsBoard
containerlab destroy -t lab/iot.clab.yml --cleanup            # ThingsBoard still running, HTTP 200
containerlab deploy  -t lab/iot.clab.yml && lab/attach-thingsboard.sh
# Management-path probes from r-home's namespace (INFO)
docker run --rm --network container:clab-iot-r-home nicolaka/netshoot:v0.17 nc -zv -w 3 172.20.20.1 8080
RESTART=0 tests/phase2.sh                                     # 34/34
tests/run_all.sh                                              # base 4, phase0 28, phase1 28, phase2 64: all PASS
```

## 5. Test results

Final `tests/run_all.sh`: **base 4/4 · Phase 0 28/28 · Phase 1 28/28 · Phase 2 64/64 — all PASS**
(Phase 2's 64 includes tests 3–7 run a second time after the restart in test 10).

| # | Test | Expected | Actual | Result |
|---|---|---|---|---|
| 1 | Earlier phases (run_all.sh) | all pass | base 4/4, P0 28/28, P1 28/28 | PASS |
| 2 | Host health | 8080 → 200; test_telemetry.sh passes | 200; 6/6 | PASS |
| 3 | Inside ThingsBoard | eth1 10.100.0.10/24; 10.0.0.0/8 via 10.100.0.1; default unchanged | as expected; default `via 172.18.0.1 dev eth0`; exactly 4 routes | PASS |
| 4 | OSPF | 5 routers learn 10.100.0.0/24 via OSPF, r-cloud connected; eth3 passive | as expected; "No Hellos (Passive interface)"; no neighbour on eth3; tcpdump 5 s: 0 OSPF packets | PASS |
| 5 | Ping 10.100.0.10 from loopbacks | r-home, r-factory, r-farm reply | all reply | PASS |
| 6 | Paths | Home r-isp1 → r-cloud; Farm r-isp2 → r-cloud; Factory prefers r-isp1 | `10.0.0.2 10.0.0.22 10.100.0.10`; `10.0.0.14 10.0.0.26 10.100.0.10`; `10.0.0.6 10.0.0.22 10.100.0.10` | PASS |
| 7 | MQTT through the lab | publish from each site router's namespace to 10.100.0.10:1883, read back via REST, packets seen on r-cloud eth3 | 3/3 values read back; capture: 7 packets each from 10.0.0.1, 10.0.0.5, 10.0.0.13 → 10.100.0.10:1883 | PASS |
| 8 | PostgreSQL private | 5432 closed on 10.100.0.10; Postgres Docker IP unreachable | refused; ping 0/2; 5432 timed out | PASS |
| 9 | Failover to the cloud | L2 down: via r-isp2 within seconds; back after restore | `10.0.0.10 10.0.0.26 10.100.0.10`, back to `10.0.0.6 …`; outage **0.2 s** | PASS |
| 10 | Restart recovery | link gone after restart; attach restores; tests 3–7 pass; 2nd run idempotent | eth1 and r-cloud eth3 gone; attach created link, address, route; tests 3–7 all PASS; 2nd run "already present", exit 0 | PASS |
| 11 | Resources | recorded | below | PASS |

### Test 8 in detail (database privacy)

From r-home's namespace (netshoot):

```
nc -zv -w 3 10.100.0.10 5432   -> connect to 10.100.0.10 port 5432 (tcp) failed: Connection refused
ping -c 2 172.18.0.2           -> 2 packets transmitted, 0 received, 100% packet loss
nc -zv -w 3 172.18.0.2 5432    -> connect to 172.18.0.2 port 5432 (tcp) timed out
(r-home would send 172.18.0.2 via: 172.18.0.2 via 172.20.20.1 dev eth0 src 172.20.20.5)
```

- **10.100.0.10:5432 → refused.** The packet reaches ThingsBoard over the lab, but nothing
  in the ThingsBoard container listens on 5432 (PostgreSQL is a different container), so its
  kernel answers with a TCP reset.
- **172.18.0.2 (PostgreSQL's Docker IP) → silence.** The lab has no route to 172.18.0.0/16,
  so r-home falls back to its management default route (eth0 → host 172.20.20.1). The host
  forwards between Docker networks only when Docker allows it, and Docker isolates separate
  bridge networks from each other, so the packets are dropped (no reply, no reset).

INFO probes from the same namespace (not pass/fail, recorded for Phase 3 and 5):

```
172.20.20.1:8080   host-published UI via mgmt eth0   -> succeeded
172.20.20.1:1883   host MQTT (bound to 127.0.0.1)    -> connection refused
172.18.0.3:8080    ThingsBoard Docker IP             -> timed out
10.100.0.10:8080   ThingsBoard UI through the lab    -> succeeded
```

So a **router** can reach the admin UI two ways: through the host's published port via its
management eth0 (the "management back door" the security plan warns about), and through
the lab (no firewall yet). MQTT is reachable only through the lab. Sensors will have no
eth0 (Phase 3), and "admin UI reachable from management only" is a Phase 5 measure.

### Test 10 in detail (restart recovery)

`docker restart thingsboard` → ThingsBoard back (HTTP 200 and MQTT) → ThingsBoard has no
eth1 and r-cloud has no eth3 (the veth pair died with the old namespace) → first run of
`lab/attach-thingsboard.sh`:

```
link:   created clab-iot-r-cloud:eth3 <-> thingsboard:eth1
tb:     added 10.100.0.10/24 on eth1
tb:     route 10.0.0.0/8 via 10.100.0.1 set
rcloud: 10.100.0.1/24 on eth3 present          <- FRR re-applied its address by itself
check:  r-cloud reaches ThingsBoard at 10.100.0.10  -> OK
```

→ tests 3–7 all PASS again → second run: every line "already present", exit 0.

### Failover (test 9) and Phase 1 re-run

| Test | Outage |
|---|---|
| Phase 2 test 9: L2 down, r-factory → 10.100.0.10 | 0.2 s |
| Phase 1 F1 link down / silent | 0.2 s / 3.2 s |
| Phase 1 F2 link down / silent | 0.2 s / 3.4 s |

### Resources (test 11: ThingsBoard + lab running)

```
               total        used        free      shared  buff/cache   available
Mem:           3.8Gi       1.7Gi       181Mi       108Mi       2.3Gi       2.1Gi
NAME                     CPU %     MEM USAGE
clab-iot-r-factory       0.02%     18.8MiB
clab-iot-r-cloud         0.03%     18.89MiB
clab-iot-r-isp1          0.04%     18.93MiB
clab-iot-r-home          0.02%     18.75MiB
clab-iot-r-isp2          0.05%     18.92MiB
clab-iot-r-farm          0.02%     18.73MiB
thingsboard              1.35%     883.2MiB
thingsboard-postgres-1   0.02%     197.7MiB
```

Same as Phase 1 (1.7–1.8 GiB used, ~2.0–2.1 GiB available): the attachment costs nothing
measurable; netshoot only runs for a moment per command.

## 6. How to check it yourself

```bash
ssh <VM_USER>@<VM_IP>
cd ~/iot-network-lab
# ThingsBoard's interfaces and routes (netshoot joins its namespace, read-only here)
docker run --rm --network container:thingsboard nicolaka/netshoot:v0.17 sh -c "ip -br -4 addr; ip route"
# Every router knows the cloud subnet
docker exec clab-iot-r-home vtysh -c "show ip route 10.100.0.0/24"
docker exec clab-iot-r-home traceroute -n -s 10.255.0.1 10.100.0.10     # 10.0.0.2, 10.0.0.22, 10.100.0.10
# Watch MQTT cross r-cloud: terminal 1
docker run --rm --network container:clab-iot-r-cloud --cap-add NET_RAW nicolaka/netshoot:v0.17 tcpdump -i eth3 -nn port 1883
# terminal 2: publish from Farm's router namespace (token from .env, not printed)
set -a; . ./.env; set +a
docker run --rm --network container:clab-iot-r-farm eclipse-mosquitto:2 \
  mosquitto_pub -h 10.100.0.10 -p 1883 -u "$TEST_DEVICE_TOKEN" -t v1/devices/me/telemetry -m '{"temperature": 30.1}'
# Recovery drill
docker restart thingsboard        # wait ~1 min, then:
lab/attach-thingsboard.sh
tests/phase2.sh                   # ~3 min, restarts ThingsBoard once; RESTART=0 to skip that
tests/run_all.sh
```

## 7. How to undo it

```bash
cd ~/iot-network-lab
git revert <Phase 2 commits>            # git log --oneline: the ones starting "Phase 2:"
containerlab destroy -t lab/iot.clab.yml --cleanup   # removes eth1/eth3; ThingsBoard keeps running
cd thingsboard && docker compose up -d                # after the revert: container back to the default name
containerlab deploy -t ../lab/iot.clab.yml            # Phase 1 lab
```

To detach ThingsBoard without reverting: destroy the lab (or delete r-cloud's eth3:
`docker exec clab-iot-r-cloud ip link del eth3`, which removes both ends). ThingsBoard's
data is unaffected either way (volume `tb-postgres-data`).

## 8. Problems and open issues

- **Plan detail corrected:** option (a) (`cap_add: NET_ADMIN` on ThingsBoard) is not
  possible with the stock image: it has no `ip` tool and runs as uid 799. Option (b), the
  netshoot helper, is used (the plan's preference anyway).
- **Wait-loop error while recreating ThingsBoard (fixed).** A start-up wait loop run with
  `set -e` aborted with curl exit 56 (connection reset while ThingsBoard was still starting).
  ThingsBoard itself was fine; the loop was re-run without `set -e`. Logged in `problems.md`.
- **Open — start order and restarts.** The lab link depends on ThingsBoard's namespace.
  Order: ThingsBoard → lab → `lab/attach-thingsboard.sh`. After any restart or recreate of
  ThingsBoard, or a VM reboot, run the attach script again (after a reboot, redeploy the lab
  with `--reconfigure` first). Nothing does this automatically yet.
- **Open (Phase 3 / 5) — management back door.** Routers keep their management eth0, and
  through it they reach the host's published port 8080 (`172.20.20.1:8080` → succeeded).
  Sensors must get no eth0 (Phase 3), and Phase 5's "admin UI from management only" must
  account for the routers' eth0 too.
- **Open (Phase 5) — no firewall yet.** Through the lab, 10.100.0.10 answers on 8080 as well
  as 1883. The r-cloud default-deny firewall comes in Phase 5.
- **Note for later demos:** netshoot v0.17 has `nmap` and `nping` but **not** `hping3`.
  Flood demos can use `nping` or a different image; decided in Phase 5.
