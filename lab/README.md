# lab/ — the main containerlab topology

`iot.clab.yml` is the whole lab (lab name `iot`). Phase 1: 6 routers and 7 links. Phase 2:
ThingsBoard attached behind r-cloud. Phase 3: per site a VLAN switch and 6 sensors; no node
has a management interface (`network-mode: none`), so use `docker exec`. Phase 4: the
sensors send telemetry to ThingsBoard (`sensors/sensor.sh`). Phase 5: `rogue-home`, an idle
attacker on sw-home's spare port eth8, and the security toggles in `security/`. Phase 6: the
sensors bind `sensors/mode/` (transport mode) and their own `pki/sensors/<device>/`
(certificate and key, read-only); the routers (image 1.1) carry WireGuard tools for the
tunnels to r-cloud (`security/wireguard.sh`). Phase 7: the switches' sensor ports are
isolated from each other while `security/port-isolation.sh` is on (set at runtime, so a
redeploy needs `security/apply-state.sh`); the sensors resend their backlog paced.

Phases 1–4 tests expect the open network: run them through `tests/run_all.sh`, or switch the
measures off first (`security/all.sh off`, afterwards `security/apply-state.sh`).

## Current topology (Phase 5)

```mermaid
graph TD
  home["r-home<br/>lo 10.255.0.1"]
  factory["r-factory<br/>lo 10.255.0.2"]
  farm["r-farm<br/>lo 10.255.0.3"]
  isp1["r-isp1<br/>lo 10.255.0.11"]
  isp2["r-isp2<br/>lo 10.255.0.12"]
  cloud["r-cloud<br/>lo 10.255.0.21"]

  home -- "L1 10.0.0.0/30 · cost 10" --- isp1
  factory -- "L2 10.0.0.4/30 · cost 10" --- isp1
  factory -- "L3 10.0.0.8/30 · cost 20" --- isp2
  farm -- "L4 10.0.0.12/30 · cost 10" --- isp2
  isp1 -. "L5 backup 10.0.0.16/30 · cost 25" .- isp2
  isp1 -- "L6 10.0.0.20/30 · cost 10" --- cloud
  isp2 -- "L7 10.0.0.24/30 · cost 10" --- cloud
  tb["ThingsBoard (ext-container)<br/>eth1 10.100.0.10"]
  cloud -- "cloud subnet 10.100.0.0/24 · eth3 passive" --- tb

  swh["sw-home"] -- "trunk eth7 ↔ eth2 · VLAN 10/20/30" --- home
  swf["sw-factory"] -- "trunk eth7 ↔ eth3 · VLAN 10/20/30" --- factory
  swm["sw-farm"] -- "trunk eth7 ↔ eth2 · VLAN 10/20/30" --- farm
  hs["Home sensors<br/>V10 temperature, humidity<br/>V20 front-door, garage-door<br/>V30 lights, power-meter<br/>10.1.x.11-12"] --- swh
  rogue["rogue-home (attacker)<br/>spare port eth8 · VLAN 999"] -.- swh
  fs["Factory sensors<br/>V10 vibration, motor-temp<br/>V20 pressure, flow<br/>V30 gas-leak, smoke<br/>10.2.x.11-12"] --- swf
  ms["Farm sensors<br/>V10 moisture, soil-ph<br/>V20 humidity, wind-speed<br/>V30 tank-level, water-flow<br/>10.3.x.11-12"] --- swm
```

Each sensor box stands for 6 containers on switch ports eth1–eth6 (2 per VLAN); gateways are
`10.<site>.<vlan>.1` on the site router's sub-interfaces. Full table with MACs: `docs/design.md`.

PostgreSQL is not in the lab; it stays on ThingsBoard's private Docker network.

Interface-level plan: `docs/design.md`.

## Commands (run from the repo root, `~/iot-network-lab`)

```bash
for i in router:1.1 switch:1.1 attacker:1.1; do docker build -t iot-lab/$i images/${i%:*}; done   # once: local images (Phase 5/6)
scripts/pki/pki.sh && scripts/pki/install_tb_tls.sh  # once: certificates + ThingsBoard's TLS volume, BEFORE deploy (Phase 6)
(cd thingsboard && docker compose up -d)            # ThingsBoard must be running first
scripts/provision_tb.sh                             # ThingsBoard devices + sensor token files, BEFORE deploy (Phase 4)
containerlab deploy  -t lab/iot.clab.yml            # start (about 10 s; OSPF FULL a few s later)
lab/attach-thingsboard.sh                           # address + route inside ThingsBoard (rerun after any ThingsBoard restart)
security/apply-state.sh                             # security measures from security/state.conf, after every deploy (Phase 5)
containerlab inspect -t lab/iot.clab.yml            # list nodes (no management IPs since Phase 3)
containerlab destroy -t lab/iot.clab.yml --cleanup  # remove routers and links (ThingsBoard keeps running)
tests/phase1.sh                                     # Phase 1 tests (~3 min; FAILOVER=0 for ~20 s)
tests/phase2.sh                                     # Phase 2 tests (~3 min; RESTART=0 skips the ThingsBoard restart)
tests/phase3.sh                                     # Phase 3 tests (~2 min)
tests/phase4.sh                                     # Phase 4 tests (~13 min; FAILOVER=0 for ~1 min)
tests/phase5.sh                                     # Phase 5 tests (~25 min; ONLY="toggles matrix" runs single tests)
tests/phase6.sh                                     # Phase 6 tests (~30 min; ONLY="pki x509 wireguard" runs single tests)
tests/phase7.sh                                     # Phase 7 tests (~60 min; ONLY="idempotent matrix" runs single tests)
tests/run_all.sh                                    # everything: phases 0-4 with security off, 5 with Phases 6-7 off, 6 with Phase 7 off, then 7
```

Talk to a router (FRR's shell is `vtysh`, Cisco-like):

```bash
docker exec -it clab-iot-r-isp1 vtysh                       # interactive; "exit" to leave
docker exec clab-iot-r-isp1 vtysh -c "show ip ospf neighbor"
docker exec clab-iot-r-home vtysh -c "show ip route"
docker exec clab-iot-r-factory traceroute -n -s 10.255.0.2 10.255.0.21
```

## Viewing the topology graph

**Option 1 — browser graph through an SSH tunnel (nothing new exposed).**
`containerlab graph` serves a web page on `0.0.0.0:50080` by default, which would open a
new port on every interface. Bind it to localhost on the VM and tunnel it from the PC:

```bash
# on the VM (leave running; Ctrl-C to stop)
containerlab graph -t lab/iot.clab.yml --srv 127.0.0.1:50080
# on the PC, in a second terminal
ssh -L 50080:127.0.0.1:50080 <VM_USER>@<VM_IP>
# then open http://localhost:50080 on the PC
```

**Option 2 — VS Code Containerlab extension.** Install the *Remote - SSH* and
*Containerlab* extensions in VS Code, connect to the VM with Remote-SSH, open
`~/iot-network-lab`. The Containerlab icon in the side bar lists the running lab; its
context menu (right-click the lab) has the graph / topology view, and per node you can
open a shell or start a packet capture. (Menu wording depends on the extension version;
this was not tested from this setup.)

**Option 3 — Mermaid / draw.io files.** `containerlab graph -t lab/iot.clab.yml --mermaid`
writes `lab/clab-iot/graph/iot.clab.mermaid` (bare node links). The labelled diagram above
is the hand-written version; GitHub renders it.

`lab/clab-iot/` is containerlab's runtime folder (certificates, graph output). It is
git-ignored and recreated on every deploy.
