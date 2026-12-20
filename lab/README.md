# lab/ — the main containerlab topology

`iot.clab.yml` is the whole lab (lab name `iot`). Phase 1: 6 routers and 7 links. Phase 2:
ThingsBoard attached behind r-cloud. Later phases add switches and sensors to the same file.

## Current topology (Phase 2)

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
```

PostgreSQL is not in the lab; it stays on ThingsBoard's private Docker network.

Interface-level plan: `docs/design.md`.

## Commands (run from the repo root, `~/iot-network-lab`)

```bash
(cd thingsboard && docker compose up -d)            # ThingsBoard must be running first
containerlab deploy  -t lab/iot.clab.yml            # start (about 10 s; OSPF FULL a few s later)
lab/attach-thingsboard.sh                           # address + route inside ThingsBoard (rerun after any ThingsBoard restart)
containerlab inspect -t lab/iot.clab.yml            # list nodes and management IPs
containerlab destroy -t lab/iot.clab.yml --cleanup  # remove routers and links (ThingsBoard keeps running)
tests/phase1.sh                                     # Phase 1 tests (~3 min; FAILOVER=0 for ~20 s)
tests/phase2.sh                                     # Phase 2 tests (~3 min; RESTART=0 skips the ThingsBoard restart)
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
