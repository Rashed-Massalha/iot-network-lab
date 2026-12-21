# Changelog

Newest entry first.

## [2026-12-21 06:00] Phase 7: ThingsBoard application layer

**Summary:** Five more on/off measures, group `application`: port-isolation (switch access ports isolated on the Linux bridge), tb-customers (customers Home/Factory/Farm own their site's devices, asset and dashboard; one user each, passwords in `.env`), tb-rate-limits (per device 20 msg/s and 600/min, tenant 300/s and 12000/min; over the limit ThingsBoard closes the session), tb-alarms (41 alarm rules: Device offline, 9 thresholds, Invalid data; alarm tables on the dashboards), login-lockout (minimum password length 12, lock above 5 failed logins). Actions `security/revoke.sh` (ThingsBoard ends the live session at once) and `security/quarantine.sh`. Sensors resend their backlog paced (≤ 5/s, newest first). Unused demo data removed. Passwords no longer on any command line. Demos 13, 15–20. Default: all on. Details: `docs/phases/phase-07-security-application.md`.

**Files added / modified / deleted:**
- Added `scripts/tb_cleanup_demo.sh`, `scripts/tb_alarm_rules.py`, `scripts/tb_test_user.sh`, `configs/thingsboard/alarm-rules.json`, `security/port-isolation.sh`, `security/tb-customers.sh`, `security/tb-rate-limits.sh`, `security/tb-alarms.sh`, `security/login-lockout.sh`, `security/revoke.sh`, `security/quarantine.sh`, `thingsboard/dashboards/widget-defaults/alarms_table.json`, `demos/lib7.sh`, `demos/13-revoke.sh`, `demos/15-customers.sh` … `demos/20-port-isolation.sh`, `tests/phase7.sh`, `docs/phases/phase-07-security-application.md`.
- Modified `security/lib.sh`, `security/all.sh`, `security/state.conf`, `security/x509.sh`, `scripts/lib.sh`, `scripts/provision_tb.sh`, `scripts/change_tb_passwords.sh`, `sensors/sensor.sh`, `thingsboard/dashboards/build_dashboards.py` and the four dashboard JSON files, `.env.example`, `.gitignore`, `tests/phase0.sh`, `tests/phase5.sh`, `tests/phase6.sh`, `tests/run_all.sh`, `lab/README.md`, `docs/design.md`, `docs/deployment.md` (section 16), `docs/thingsboard-guide.md` (sections 1, 3.6, 4, 6.7, 7, 8), `docs/problems.md`, `docs/phases/README.md`.

**Commands run on the server:**
```bash
tests/run_all.sh                     # baseline before Phase 7: all PASS
scripts/tb_cleanup_demo.sh           # after a database backup (backups/, git-ignored)
security/apply-state.sh              # the five measures on
scripts/provision_tb.sh              # dashboards with alarm tables
containerlab deploy -t lab/iot.clab.yml --reconfigure && lab/attach-thingsboard.sh && security/apply-state.sh
demos/run_all.sh --quiet 13 15 16 17 18 19 20
tests/run_all.sh
```

**How to verify:**
```bash
security/all.sh status application   # 5 x on
demos/run_all.sh --quiet 13 15 16 17 18 19 20
ONLY="idempotent matrix" tests/phase7.sh
```

**Notes / open issues:** A customer user can read (not change) its own devices' credentials (certificates with x509 on). "Energy counter going backwards" is not a rule. The lockout also applies to sysadmin and tenant; unlock steps in the ThingsBoard guide 7.4. ThingsBoard allows one session per device: a second login with the same credentials closes the first.

## [2026-12-21 02:10] Phase 6: encryption (MQTT over TLS, X.509 per sensor, WireGuard)

**Summary:** Three more on/off measures: mqtt-tls (sensors use MQTT over TLS on 8883 and verify ThingsBoard's certificate; r-cloud drops plain 1883 from the sites), x509 (each sensor logs in with its own client certificate; switching back restores the same tokens), wireguard (tunnels from the site routers to r-cloud between loopbacks; only site VLANs ↔ 10.100.0.0/24 inside, by policy routing). A lab PKI (EC P-256) and ThingsBoard's TLS listener (key in a volume owned by uid 799). Demos 11, 12, 14. Default: all on. Details: `docs/phases/phase-06-security-encryption.md`.

**Files added / modified / deleted:**
- Added `scripts/pki/pki.sh`, `scripts/pki/install_tb_tls.sh`, `security/mqtt-tls.sh`, `security/x509.sh`, `security/wireguard.sh`, `configs/security/mqtt-tls.nft`, `configs/security/wireguard.nft`, `sensors/mode/README.md`, `demos/11-tls.sh`, `demos/12-wireguard.sh`, `demos/14-x509.sh`, `tests/pcap_mqtt.py`, `tests/phase6.sh`, `docs/phases/phase-06-security-encryption.md`.
- Modified `.gitignore`, `thingsboard/docker-compose.yml`, `sensors/sensor.sh`, `lab/iot.clab.yml`, `images/router/Dockerfile` (1.1), `images/attacker/Dockerfile` (1.1), `configs/security/sites/*.nft`, `security/lib.sh`, `security/all.sh`, `security/apply-state.sh`, `security/state.conf`, `scripts/provision_tb.sh`, `demos/03 05 07 09 10`, `demos/lib.sh`, `demos/run_all.sh`, `tests/phase4.sh`, `tests/phase5.sh`, `tests/run_all.sh`, `docs/design.md`, `docs/deployment.md` (section 15), `docs/thingsboard-guide.md` (5.2, 6.7, log), `docs/problems.md`, `docs/phases/README.md`, `lab/README.md`.

**Commands run on the server:**
```bash
scripts/pki/pki.sh && scripts/pki/install_tb_tls.sh       # keys never shown
docker build -t iot-lab/router:1.1 images/router; docker build -t iot-lab/attacker:1.1 images/attacker
(cd thingsboard && docker compose up -d thingsboard-ce)
containerlab deploy -t lab/iot.clab.yml --reconfigure && lab/attach-thingsboard.sh && security/apply-state.sh
tests/run_all.sh       # 1st run: 4 problems, fixed; 2nd run: phases 0-5 PASS, phase 6 80/82
ONLY=failover tests/phase6.sh   # after changing the F3b check: 20/20
```

**How to verify:**
```bash
security/all.sh status encryption      # 3 x on
demos/run_all.sh --quiet 11 12 14      # 3 x PASS
ONLY="pki tls_listener x509 wireguard" tests/phase6.sh
```

**Notes / open issues:** After every deploy or ThingsBoard restart: `lab/attach-thingsboard.sh`, then `security/apply-state.sh`. Demo captures in `demos/captures/` contain tokens: never commit or share. Certificates expire 2028-12-19 (renew: `scripts/pki/pki.sh renew`, `security/x509.sh refresh`). ThingsBoard has no revocation list: revoke by changing or deleting the device's credentials.

## [2026-12-21 00:30] Phase 5: network-layer security measures

**Summary:** Nine security measures, each an on/off script with a before/after demo: VLAN ACL with source address check, site isolation, dead VLAN for spare ports, MAC allowlist, rate-limited drop logging, passive OSPF, OSPF HMAC-SHA256 authentication, default-deny firewall on r-cloud, rate limits. MSS clamping is always on. Default: all on. Failover F1–F4 passes with everything on. Details: `docs/phases/phase-05-security-network.md`.

**Files added / modified / deleted:**
- Added `images/router/`, `images/attacker/`, `configs/security/`, `security/`, `demos/01-10` + `lib.sh` + `run_all.sh`, `tests/phase5.sh`, `docs/phases/phase-05-security-network.md`.
- Modified `images/switch/Dockerfile` (1.1), `lab/iot.clab.yml`, `configs/switches/`, `tests/run_all.sh`, `tests/phase3.sh`, `.env.example`, `docs/design.md`, `docs/deployment.md` (section 14), `docs/thingsboard-guide.md` (5.1, log), `docs/problems.md`, `docs/phases/README.md`, `lab/README.md`.

**Commands run on the server:**
```bash
for i in router:1.0 switch:1.1 attacker:1.0; do docker build -t iot-lab/$i images/${i%:*}; done
printf 'OSPF_AUTH_KEY=%s\n' "$(openssl rand -hex 16)" >> .env        # key not shown
containerlab deploy -t lab/iot.clab.yml --reconfigure && lab/attach-thingsboard.sh && security/apply-state.sh
tests/run_all.sh       # phases 0-4 PASS (security off); phase 5 54/56, test 6 fixed and repeated: PASS
```

**How to verify:**
```bash
security/all.sh status                 # 9 x on
demos/run_all.sh --quiet               # 10 x PASS, about 6 min
ONLY="toggles matrix" tests/phase5.sh  # about 1 min
```

**Notes / open issues:** After every deploy run `lab/attach-thingsboard.sh` and then `security/apply-state.sh`. Never `write memory` in vtysh while ospf-auth is on (the key would end up in `configs/frr/`). MQTT is still unencrypted (Phase 6).

## [2026-12-20 19:30] Phase 4: sensors send telemetry; devices, dashboards, failover with data

**Summary:** The 18 sensors send a reading every 5 s to ThingsBoard over the lab, each over one persistent MQTT connection in a restart loop with a random 2–5 s delay. An idempotent script provisions 16 device profiles, 18 devices with attributes, 3 site assets, the token files and 4 dashboards. Readings carry their own timestamps and are sent again after a lost connection, so F1–F4 lose no data. Details: `docs/phases/phase-04-sensors-data.md`.

**Files added / modified / deleted:**
- Added `sensors/` (`sensor.sh`, `lib.awk`, `types/*.awk`, `devices.conf`, `ranges.conf`; `tokens/` is git-ignored), `scripts/provision_tb.sh`, `thingsboard/dashboards/` (generator, widget defaults, 4 dashboards), `tests/phase4.sh`, `tests/tb_query.py`, `tests/check_dashboards.py`, `docs/phases/phase-04-sensors-data.md`.
- Modified `.gitignore`, `lab/iot.clab.yml`, `configs/sensors/sensor-init.sh`, `tests/run_all.sh`, `docs/thingsboard-guide.md` (section 6, log), `docs/design.md`, `docs/deployment.md` (section 13), `docs/problems.md`, `docs/phases/README.md`, `lab/README.md`.

**Commands run on the server:**
```bash
scripts/provision_tb.sh
containerlab deploy -t lab/iot.clab.yml --reconfigure && lab/attach-thingsboard.sh
tests/run_all.sh                # base 4, P0 28, P1 28, P2 64, P3 44, P4 39: all PASS
```

**How to verify:**
```bash
cd ~/iot-network-lab && FAILOVER=0 tests/phase4.sh      # ~1 min; without FAILOVER=0 ~13 min
scripts/provision_tb.sh | tail -1                       # Done: 0 changes.
docker logs --tail 5 clab-iot-home-temperature
```

**Notes / open issues:** Run `scripts/provision_tb.sh` before deploying on a new machine (the token files must exist). MQTT is still unencrypted (Phase 6). The look of the dashboards needs a check by eye (guide section 6.1).

## [2026-12-20 17:30] Phase 3: sites, switches, VLANs, 18 sensors; management back door closed

**Summary:** Each site has a VLAN-filtering Linux-bridge switch, 6 sensor containers in VLANs 10/20/30 with fixed MACs, and an 802.1Q trunk to the site router, which routes between the VLANs with sub-interfaces (router-on-a-stick). The 9 sensor subnets are in OSPF. Every lab node now runs with `network-mode: none`, so nothing in the lab can reach the host except through r-cloud to ThingsBoard. No filtering and no telemetry yet. Details: `docs/phases/phase-03-sites.md`.

**Files added / modified / deleted:**
- Added `images/switch/Dockerfile` (`iot-lab/switch:1.0`), `configs/switches/vlan-switch.sh`, `configs/switches/sw-{home,factory,farm}.conf`, `configs/sensors/sensor-init.sh`, `configs/frr/common/vlan-subifs.sh`, `tests/phase3.sh`, `docs/phases/phase-03-sites.md`.
- Modified `lab/iot.clab.yml` (groups, 3 switches, 18 sensors, 21 links with fixed MACs, `network-mode: none`), `configs/frr/r-{home,factory,farm}/frr.conf` (VLAN gateways), `tests/run_all.sh`, `tests/phase1.sh` + `tests/phase2.sh` (failover pings via iputils/netshoot; test 8), `docs/design.md` (site LANs, MAC table), `docs/deployment.md` (switch image, section 12), `docs/thingsboard-guide.md`, `docs/problems.md`, `docs/phases/README.md`, `lab/README.md`.

**Commands run on the server:**
```bash
docker build -t iot-lab/switch:1.0 images/switch
containerlab destroy -t lab/iot.clab.yml --cleanup && containerlab deploy -t lab/iot.clab.yml
lab/attach-thingsboard.sh
tests/phase3.sh                 # 43/43
tests/run_all.sh                # base 4, P0 28, P1 28, P2 64, P3 44: all PASS (after the ping fix)
```

**How to verify:**
```bash
cd ~/iot-network-lab && tests/run_all.sh
docker exec clab-iot-sw-home bridge vlan show
docker exec clab-iot-home-lights traceroute -n 10.100.0.10      # 10.1.30.1 10.0.0.2 10.0.0.22 10.100.0.10
```

**Notes / open issues:** Switch image must exist locally before deploy. Router failover tests now ping with iputils (BusyBox ping exits on "Network unreachable" now that routers have no default route). All lab nodes run privileged (containerlab default), relevant for Phase 5 MAC allowlisting. VLAN interfaces are not passive and nothing is filtered yet (Phase 5).

## [2026-12-20 16:30] Phase 2: ThingsBoard inside the lab (10.100.0.10 behind r-cloud)

**Summary:** ThingsBoard got a second interface in the lab (10.100.0.10/24 on r-cloud eth3) through a containerlab ext-container node; every router learns the cloud subnet via OSPF and MQTT from the sites crosses the lab routers. PostgreSQL stays private and host access is unchanged. `lab/attach-thingsboard.sh` restores the link after ThingsBoard restarts. Details: `docs/phases/phase-02-cloud-attachment.md`.

**Files added / modified / deleted:**
- Modified `thingsboard/docker-compose.yml` — `container_name: thingsboard`.
- Modified `configs/frr/r-cloud/frr.conf` — eth3 10.100.0.1/24, OSPF area 0, passive.
- Modified `lab/iot.clab.yml` — `thingsboard` ext-container node and link r-cloud:eth3 <-> thingsboard:eth1.
- Added `lab/attach-thingsboard.sh` — idempotent veth + address + route via netshoot.
- Added `tests/phase2.sh`; modified `tests/run_all.sh` (runs it).
- Added `docs/phases/phase-02-cloud-attachment.md`; modified `docs/design.md`, `docs/deployment.md` (netshoot pin, section 11 start order/recovery), `docs/thingsboard-guide.md` (section 5, log), `docs/problems.md`, `docs/phases/README.md`, `lab/README.md`.

**Commands run on the server:**
```bash
docker pull nicolaka/netshoot:v0.17
(cd thingsboard && docker compose up -d)                 # recreate as "thingsboard"; data fingerprints identical
containerlab destroy -t lab/iot.clab.yml --cleanup && containerlab deploy -t lab/iot.clab.yml
lab/attach-thingsboard.sh; lab/attach-thingsboard.sh     # 2nd run: nothing to do
tests/run_all.sh                                         # base 4/4, phase0 28/28, phase1 28/28, phase2 64/64
```

**How to verify:**
```bash
cd ~/iot-network-lab && tests/run_all.sh
docker exec clab-iot-r-farm traceroute -n -s 10.255.0.3 10.100.0.10     # 10.0.0.14 10.0.0.26 10.100.0.10
```

**Notes / open issues:** After any ThingsBoard restart or a VM reboot run `lab/attach-thingsboard.sh` (order: ThingsBoard → lab → attach). Routers' management eth0 reaches the host's published 8080 (Phase 5). netshoot has no hping3.

## [2026-12-20 16:20] Phase 1 done: core routed network (L5 cost 25)

**Summary:** Finished Phase 1. After the F2 finding the user chose to lower the L5 backup cost from 100 to 25, so Home (and Farm) fail over across the ISP backup link instead of transiting the Factory site router. All suites pass; failover takes 0.2 s when a link goes down and 3.4 s when it fails silently. Details: `docs/phases/phase-01-core-network.md`.

**Files added / modified / deleted:**
- Modified `configs/frr/r-isp1/frr.conf`, `configs/frr/r-isp2/frr.conf` — L5 (eth3) cost 100 → 25.
- Modified `docs/design.md` — L5 cost 25 and why; `lab/iot.clab.yml` — comment.
- Added `lab/README.md` — labelled Mermaid topology, lab commands, safe ways to view the graph.
- Added `docs/phases/phase-01-core-network.md`; modified `docs/phases/README.md` (Phase 1 done), `docs/deployment.md` (section 10), `docs/problems.md` (F2 fixed).

**Commands run on the server:**
```bash
containerlab destroy -t lab/iot.clab.yml --cleanup && containerlab deploy -t lab/iot.clab.yml
docker exec clab-iot-r-isp1 vtysh -c "show ip ospf interface eth3"     # Cost: 25
tests/run_all.sh                                                    # base 4/4, phase0 28/28, phase1 28/28
docker exec clab-iot-r-isp2 ip link set eth4 down; docker exec clab-iot-r-farm traceroute -n -s 10.255.0.3 10.255.0.21; docker exec clab-iot-r-isp2 ip link set eth4 up
containerlab graph -t lab/iot.clab.yml --mermaid
```

**How to verify:**
```bash
cd ~/iot-network-lab && tests/run_all.sh
docker exec clab-iot-r-isp1 ip link set eth4 down && sleep 2 && docker exec clab-iot-r-home traceroute -n -s 10.255.0.1 10.255.0.21; docker exec clab-iot-r-isp1 ip link set eth4 up
```

**Notes / open issues:** FRR image lacks iptables/nft/conntrack (Phase 5). r-cloud eth3 reserved for Phase 2. Lab links do not survive a VM reboot (redeploy with `--reconfigure`).

## [2026-12-20 16:05] Phase 1 (in progress): core routers, OSPF, tests — F2 blocked on a design decision

**Summary:** Built the core routed network exactly as designed: 6 FRR 10.7.1 routers, 7 point-to-point links, OSPF area 0 with 1 s / 4 s timers and the planned costs. All tests pass except F2: when L6 fails, OSPF reroutes Home through the dual-homed Factory router (cost 50) instead of the L5 backup (cost 120). Stopped for a decision instead of changing the costs.

**Files added / modified / deleted:**
- Added `lab/iot.clab.yml` — lab "iot": 6 routers, links L1–L7; reserved interfaces documented.
- Added `configs/frr/<router>/frr.conf`, `daemons` (ospfd=yes), `vtysh.conf` for r-home, r-factory, r-farm, r-isp1, r-isp2, r-cloud.
- Added `tests/phase1.sh` — containers, OSPF neighbours, 30 loopback pairs, normal paths, F1/F2 failover (link-down and silent modes) with outage measurement.
- Modified `docs/problems.md` — F2 design issue (open) and a test timing bug (fixed).

**Commands run on the server:**
```bash
containerlab deploy -t lab/iot.clab.yml
tests/phase1.sh                                  # 26 passed, 2 failed (both F2 "path during failure")
```

**How to verify:**
```bash
cd ~/iot-network-lab && tests/phase1.sh
docker exec clab-iot-r-isp1 vtysh -c "show ip ospf neighbor"
```

**Notes / open issues:** F2 path (see problems.md). r-isp1 and r-isp2 have 4 OSPF neighbours each, not 3 as the Phase 1 prompt expected (each has 4 links). Phase 1 docs (phase file, guide entries) are finished after the F2 decision.

## [2026-12-20 15:45] Phase 0: prep (layout, design, passwords, images, guide)

**Summary:** Prepared the repo and server for the real network: folder layout, the full target design, a ThingsBoard user guide and pinned images (FRR 10.7.1). The public ThingsBoard demo passwords were replaced with random ones kept only in `.env`. Details: `docs/phases/phase-00-prep.md`.

**Files added / modified / deleted:**
- Added `lab/`, `configs/frr/`, `sensors/`, `security/`, `demos/`, `tests/`, `docs/phases/` — layout for later phases.
- Added `docs/design.md` — full target design; `docs/IoT network lab security plan.docx` — the source plan.
- Added `scripts/change_tb_passwords.sh` — replaces the 3 demo passwords via the REST API, writes them to `.env`, never prints them.
- Added `tests/lib.sh`, `tests/phase0.sh`, `tests/base.sh`, `tests/run_all.sh` — test helpers and suites.
- Added `docs/thingsboard-guide.md`, `docs/phases/README.md`, `docs/phases/phase-00-prep.md`.
- Modified `.env.example` (account placeholders), `.gitignore` (`backups/`), `docs/deployment.md` (pinned images, password step, tests).

**Commands run on the server:**
```bash
docker pull quay.io/frrouting/frr:10.7.1; docker pull alpine:3.22; docker pull eclipse-mosquitto:2
scripts/change_tb_passwords.sh            # twice (2nd run: all skipped)
scripts/test_telemetry.sh 24.5
free -h; df -h /; docker stats --no-stream
tests/phase0.sh; tests/base.sh
```

**How to verify:**
```bash
cd ~/iot-network-lab && tests/phase0.sh && tests/base.sh   # 28 + 4 passed
```

**Notes / open issues:** FRR 10.7.1 image has no iptables/nft/conntrack (needed in Phase 5). VM password still to be changed by the user (`passwd`). No swap yet (user will add it).

## [2026-12-20 14:55] Publish repository to private GitHub repo

**Summary:** The project is now backed up in a private GitHub repository. The server keeps the working copy; pushes go through a clone on the PC, because the server has no GitHub credentials.

**Files added / modified / deleted:**
- Modified `docs/CHANGELOG.md` — this entry.
- Modified `docs/deployment.md` — added "8. Source control (GitHub)" with the push workflow.

**Commands run on the server:**
```bash
# none on the server besides committing the docs; on the PC:
gh repo create <GITHUB_USER>/iot-network-lab --private
git clone ssh://<VM_USER>@<VM_IP>/home/<VM_USER>/iot-network-lab
git remote add github https://github.com/<GITHUB_USER>/iot-network-lab.git
git push -u github main
```

**How to verify:**
```bash
gh repo view <GITHUB_USER>/iot-network-lab --json visibility,url   # "PRIVATE"
git ls-remote https://github.com/<GITHUB_USER>/iot-network-lab.git main   # same hash as: git -C ~/iot-network-lab rev-parse main
```

**Notes / open issues:** The server cannot push directly. To push from the server instead, add a GitHub deploy key (write access) for the VM later.

## [2026-12-20 14:40] Base environment: ThingsBoard + Containerlab smoke test

**Summary:** Set up the base pieces of the IoT network lab on the home Ubuntu 24.04 VM: Docker, Docker Compose and containerlab, ThingsBoard CE 4.3.1.9 with PostgreSQL 18 (demo data loaded), an MQTT end-to-end telemetry test, and a two-node containerlab smoke test. The real network topology is not built yet.

**Files added / modified / deleted:**
- Added `README.md` — project overview and layout.
- Added `.gitignore` — ignores `.env`, keys, containerlab runtime folders.
- Added `.env.example` — placeholder template for `.env` (real `.env` is git-ignored, mode 600; `thingsboard/.env` is a symlink to it).
- Added `thingsboard/docker-compose.yml` — postgres:18 (volume `tb-postgres-data`, healthcheck, no ports) + tb-node:4.3.1.9 (ports only `8080` and `127.0.0.1:1883`, password from `.env`).
- Added `scripts/install_base.sh` — installs Docker (signed apt repo) and containerlab 0.83.0 (checksum-verified .deb), adds user to `docker` and `clab_admins`.
- Added `scripts/lib.sh` — shared helpers (`.env` loading, ThingsBoard login).
- Added `scripts/create_test_device.sh` — creates device `test-sensor-01` and stores its token in `.env` without printing it.
- Added `scripts/test_telemetry.sh` — MQTT publish + REST check, wrong-token rejection, health check.
- Added `lab-test/test.clab.yml` — two Alpine nodes, n1:eth1 10.0.0.1/30 ↔ n2:eth1 10.0.0.2/30.
- Added `docs/deployment.md`, `docs/problems.md`, `docs/CHANGELOG.md`.

**Commands run on the server:**
```bash
sudo bash ~/iot-network-lab/scripts/install_base.sh      # run by the user (sudo password)
cd ~/iot-network-lab && cp .env.example .env              # + random POSTGRES_PASSWORD via openssl, chmod 600
ln -sfn ../.env thingsboard/.env
cd thingsboard && docker compose pull
docker compose run --rm -e INSTALL_TB=true -e LOAD_DEMO=true thingsboard-ce
docker compose up -d
cd .. && scripts/create_test_device.sh && scripts/test_telemetry.sh 24.5
cd lab-test && containerlab deploy -t test.clab.yml
docker exec clab-smoke-test-n1 ping -c 3 10.0.0.2
containerlab inspect -t test.clab.yml && containerlab destroy -t test.clab.yml --cleanup
```

**Results:**
- Task 1 (environment): PASS — Ubuntu 24.04.5, 2 vCPU Ryzen 5 3500, 3.8 GiB RAM, 48 GB disk; Docker 29.10.2, Compose v5.8.1, containerlab 0.83.0; docker works without sudo.
- Task 2 (ThingsBoard): PASS — install with demo data finished; UI answered HTTP 200 ~35 s after start; only `0.0.0.0:8080` and `127.0.0.1:1883` listen.
- Task 3 (telemetry): PASS — temperature 24.5 published over MQTT and returned by the REST API; wrong token refused (`Connection Refused: not authorised`, exit 5); ThingsBoard kept running (0 restarts).
- Task 4 (containerlab): PASS — n1 → n2 ping 3/3, 0% loss; destroy left no containers. **containerlab did NOT need sudo** (user is in `clab_admins`).

**How to verify:**
```bash
cd ~/iot-network-lab
docker compose -f thingsboard/docker-compose.yml ps
curl -s -o /dev/null -w "%{http_code}\n" http://localhost:8080          # 200
scripts/test_telemetry.sh 24.5                                          # 6 passed, 0 failed
cd lab-test && containerlab deploy -t test.clab.yml && docker exec clab-smoke-test-n1 ping -c 3 10.0.0.2 && containerlab destroy -t test.clab.yml --cleanup
git -C ~/iot-network-lab ls-files | grep -c '^\.env$'                   # 0 (.env not committed)
```

**Notes / open issues:**
- Default ThingsBoard passwords (sysadmin, tenant, customer) are still the demo ones — change them in the web UI, then update `TB_TENANT_PASSWORD` in `.env`.
- Port 8080 is published on all interfaces and bypasses ufw (ufw status not checked; it needs sudo). The VM sits on a libvirt NAT network, so 8080 is reachable from the host PC and Tailscale peers only.
- The VM user's password was shared in chat during setup — change it with `passwd`.
- git identity for this repo is set locally to `cloudstudent <cloudstudent@cloud-project-vm>`; change with `git config user.name/user.email` if needed.
