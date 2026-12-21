# Deployment guide — IoT network lab

Every step needed to rebuild the server from a fresh Ubuntu Server 24.04 install,
as exact, repeatable commands. Placeholders: `<VM_IP>` (server address),
`<VM_USER>` (Linux user), `<ACCESS_TOKEN>` (ThingsBoard device token).
Real passwords, tokens and IPs are never written here; they live only in `.env`
on the server (git-ignored).

---

## VM specs and installed software

Recorded on 2026-12-20 (Task 1).

| Item | Value |
|---|---|
| Host | Home PC, VM under KVM (libvirt), hostname `cloud-project-vm` |
| OS | Ubuntu 24.04.5 LTS (Noble) |
| Kernel | 6.8.0-155-generic |
| CPU | 2 vCPU — AMD Ryzen 5 3500 6-Core Processor (AMD-V, KVM full virtualization) |
| RAM | 3.8 GiB, no swap |
| Disk | 48 GB root (`/dev/vda1`), ~42 GB free after this setup |
| Network | `enp6s0` on the libvirt default NAT network; remote access via Tailscale (`tailscale0`) |
| Remote access | OpenSSH (key-based login) over Tailscale 1.106.4 |
| Docker Engine | 29.10.2 (Docker's official apt repo) |
| Docker Compose | v5.8.1 (plugin) |
| containerlab | 0.83.0 (commit fb20edd45) |
| git | 2.43.0 |
| ThingsBoard CE | `thingsboard/tb-node:4.3.1.9` (OpenJDK 25.0.5.1 inside the image) |
| PostgreSQL | `postgres:18` (server 18.7) |
| MQTT test client | `eclipse-mosquitto:2` (mosquitto_pub) |
| Lab test image | `alpine:3.22` |
| FRR (routers) | `quay.io/frrouting/frr:10.7.1` (Phase 0) |
| Debug toolbox | `nicolaka/netshoot:v0.17` (Phase 2; never a lab node) |
| Lab routers | `iot-lab/router:1.1`, built locally from `images/router/Dockerfile`: FRR 10.7.1 + nftables 1.1.3, conntrack-tools 1.4.8, ulogd 2.0.9 (Phase 5), wireguard-tools (wg) 1.0.20250521 (Phase 6) |
| Lab switches | `iot-lab/switch:1.1`, built locally from `images/switch/Dockerfile`: iproute2 + nftables (Phase 5; 1.0 in Phase 3 had no nftables) |
| Attacker toolbox | `iot-lab/attacker:1.1`, built locally from `images/attacker/Dockerfile`: nmap and nping 7.97, tcpdump, mosquitto clients, curl, iproute2, FRR 10.2 (Phase 5), openssl 3.5 (Phase 6) |
| Lab sensors | `eclipse-mosquitto:2` (Phase 3) |

### Pinned container images

Always use these exact tags (pinned in Phase 0, 2026-12-20). To rebuild:

```bash
docker pull quay.io/frrouting/frr:10.7.1   # routers; newest stable FRR 10.x on 2026-12-20
docker pull alpine:3.22                    # switches, sensors, smoke test
docker pull eclipse-mosquitto:2            # mosquitto_pub / mosquitto_sub
docker pull thingsboard/tb-node:4.3.1.9    # via docker compose pull
docker pull postgres:18                    # via docker compose pull
docker pull nicolaka/netshoot:v0.17        # debug toolbox + ThingsBoard attach helper (Phase 2)
```

| Image | Tag | Image ID |
|---|---|---|
| quay.io/frrouting/frr | 10.7.1 | e995beaa50fd (digest `sha256:e995beaa50fdc9edb35eadcfefa29b7f062cc06f2b812613789b68fa541554d2`) |
| alpine | 3.22 | 49340b346798 |
| eclipse-mosquitto | 2 | fa12172a0513 |
| thingsboard/tb-node | 4.3.1.9 | 3795fa72d86f |
| postgres | 18 | 5bf055c7e002 |
| nicolaka/netshoot | v0.17 | 7c6d613e96cb (latest release on 2026-12-20) |
| iot-lab/switch (local build) | 1.0 | a31221e0023b (Alpine 3.22 + iproute2 6.15.0-r0, 16.8 MB) |
| iot-lab/switch (local build) | 1.1 | ddaad667f8a9 (+ nftables, 20.2 MB) |
| iot-lab/router (local build) | 1.1 | edad5ea09ba9 (FRR 10.7.1 + nftables, conntrack, ulogd, wg; 301 MB) |
| iot-lab/attacker (local build) | 1.1 | aa45e507e7f9 (Alpine 3.22 + tools + openssl, 92.9 MB) |

Commands used to collect these:

```bash
lsb_release -ds; uname -r
nproc; lscpu | grep -E "Model name|Hypervisor|Virtualization"
free -h; df -h /
docker version; docker compose version; containerlab version; git --version
```

---

## 1. Remote access (SSH key over Tailscale)

The VM runs at home; it is reached over Tailscale. On your PC, install Tailscale,
log in with the same account as the VM, then check:

```bash
tailscale ping <VM_IP>
```

Install your SSH public key on the VM once (asks for the VM password one time):

```bash
ssh-keygen -t ed25519                     # on your PC, if you have no key yet
ssh <VM_USER>@<VM_IP> "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '<YOUR_PUBLIC_KEY>' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
ssh <VM_USER>@<VM_IP> hostname           # must work without a password prompt
```

## 2. Get the project

```bash
git clone <REPO_URL> ~/iot-network-lab    # or copy the folder to ~/iot-network-lab
cd ~/iot-network-lab
```

## 3. Install Docker, Docker Compose and containerlab (needs sudo)

`scripts/install_base.sh` does all of it: Docker's official GPG-signed apt repo,
containerlab's GitHub release `.deb` (checked against the release `checksums.txt`),
and it adds the user to the `docker` and `clab_admins` groups so neither tool needs sudo.

```bash
sudo bash ~/iot-network-lab/scripts/install_base.sh
exit                                      # log out and SSH in again so the new groups apply
```

What the script runs, for reference:

```bash
sudo apt-get update && sudo apt-get install -y ca-certificates curl jq
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" | sudo tee /etc/apt/sources.list.d/docker.list
sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
V=0.83.0
curl -fsSLO https://github.com/srl-labs/containerlab/releases/download/v$V/containerlab_${V}_linux_amd64.deb
curl -fsSLO https://github.com/srl-labs/containerlab/releases/download/v$V/checksums.txt
grep " containerlab_${V}_linux_amd64.deb$" checksums.txt | sha256sum -c -
sudo apt-get install -y ./containerlab_${V}_linux_amd64.deb
sudo usermod -aG docker,clab_admins $USER
```

Verify (after logging in again):

```bash
id                                        # must list docker and clab_admins
docker run --rm hello-world               # works without sudo
docker compose version
containerlab version
```

## 4. Create the secrets file `.env`

```bash
cd ~/iot-network-lab
umask 077
cp .env.example .env
PW=$(openssl rand -base64 48 | tr -d '/+=\n' | cut -c1-32)
sed -i "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=$PW|" .env; unset PW
sed -i "s|^TB_TENANT_PASSWORD=.*|TB_TENANT_PASSWORD=<TENANT_PASSWORD>|" .env   # "tenant" until you change it in the UI
chmod 600 .env
ln -sfn ../.env thingsboard/.env          # docker compose reads thingsboard/.env
git status --short                        # .env must NOT appear
```

## 5. Install and start ThingsBoard CE

`thingsboard/docker-compose.yml`: postgres:18 (volume `tb-postgres-data`, no published
ports, `pg_isready` healthcheck) and `thingsboard/tb-node:4.3.1.9`.
Published ports: only `8080` (web UI / REST) and `127.0.0.1:1883` (MQTT, VM-local only).
7070, 8883 and the CoAP/LwM2M UDP ports are deliberately **not** published.

> Docker-published ports bypass ufw. Port 8080 is reachable by anything that can
> reach the VM (libvirt host, Tailscale peers). Do not add more `ports:` entries.

```bash
cd ~/iot-network-lab/thingsboard
docker compose config --quiet             # validates the file and that POSTGRES_PASSWORD is set
docker compose pull
# One-time database initialisation with demo data (takes ~1-2 min):
docker compose run --rm -e INSTALL_TB=true -e LOAD_DEMO=true thingsboard-ce
# Start:
docker compose up -d
docker compose logs -f thingsboard-ce     # wait for "Started ThingsboardServerApplication", then Ctrl-C
curl -s -o /dev/null -w "%{http_code}\n" http://localhost:8080   # expect 200
docker compose ps
ss -tln | grep -E ':(8080|1883|5432|7070|8883) '                 # only 0.0.0.0:8080 and 127.0.0.1:1883
```

Open the UI at `http://<VM_IP>:8080`. A fresh install has the public demo logins
`sysadmin@thingsboard.org` / `sysadmin`, `tenant@thingsboard.org` / `tenant`,
`customer@thingsboard.org` / `customer`. Replace them right away (Phase 0):

```bash
cd ~/iot-network-lab
scripts/change_tb_passwords.sh            # random passwords -> .env (TB_SYSADMIN/TENANT/CUSTOMER_PASSWORD), never printed
grep '^TB_.*_PASSWORD=' .env              # read them when you need to log in
```

The script is idempotent (accounts that already use the `.env` password are skipped).
If you later change a password in the UI, update the matching key in `.env`.
See `docs/thingsboard-guide.md` for using the UI.

Useful operations:

```bash
docker compose stop | start | restart thingsboard-ce
docker compose down                       # stops; data stays in volume tb-postgres-data
docker volume inspect tb-postgres-data
```

## 6. Test device and end-to-end telemetry test

```bash
cd ~/iot-network-lab
scripts/create_test_device.sh             # creates "test-sensor-01", writes TEST_DEVICE_TOKEN into .env (not printed)
scripts/test_telemetry.sh 24.5            # publish 24.5 over MQTT, verify via REST, wrong-token test, health check
scripts/test_telemetry.sh                 # same with a random value
```

Manual equivalent:

```bash
docker run --rm --network host eclipse-mosquitto:2 mosquitto_pub -h 127.0.0.1 -p 1883 \
  -u <ACCESS_TOKEN> -t v1/devices/me/telemetry -m '{"temperature": 24.5}'
JWT=$(curl -s -X POST http://localhost:8080/api/auth/login -H 'Content-Type: application/json' \
  -d '{"username":"tenant@thingsboard.org","password":"<TENANT_PASSWORD>"}' | jq -r .token)
ID=$(curl -s "http://localhost:8080/api/tenant/devices?deviceName=test-sensor-01" -H "X-Authorization: Bearer $JWT" | jq -r .id.id)
curl -s "http://localhost:8080/api/plugins/telemetry/DEVICE/$ID/values/timeseries?keys=temperature" -H "X-Authorization: Bearer $JWT"
```

A wrong token is refused by the broker with
`Connection Refused: not authorised` (mosquitto_pub exit code 5).

## 7. Containerlab smoke test

```bash
cd ~/iot-network-lab/lab-test
containerlab deploy -t test.clab.yml      # no sudo needed (user is in clab_admins)
docker exec clab-smoke-test-n1 ping -c 3 10.0.0.2
containerlab inspect -t test.clab.yml
containerlab destroy -t test.clab.yml --cleanup
docker ps -a --filter label=containerlab  # must be empty
```

## 8. Source control (GitHub)

The repo is mirrored to a **private** GitHub repo. The server is the working copy;
it has no GitHub credentials, so pushes go through a clone on the PC (with `gh auth login` done there).

One-time setup on the PC:

```bash
gh repo create <GITHUB_USER>/iot-network-lab --private
git clone ssh://<VM_USER>@<VM_IP>/home/<VM_USER>/iot-network-lab
cd iot-network-lab
git remote rename origin server
git remote add github https://github.com/<GITHUB_USER>/iot-network-lab.git
git push -u github main
```

After each commit on the server, from the PC clone:

```bash
git pull server main
git push github main
```

To rebuild the VM from GitHub instead of copying the folder:
`git clone https://github.com/<GITHUB_USER>/iot-network-lab.git ~/iot-network-lab`
(needs GitHub credentials on the VM, since the repo is private), then continue at step 3.

## 9. Tests

```bash
cd ~/iot-network-lab
tests/run_all.sh          # every suite in order: base, phase0, phase1, ... with a summary
tests/base.sh             # telemetry test + containerlab smoke test
tests/phase0.sh           # layout, docs, ThingsBoard passwords, pinned images, no secrets in git
tests/phase1.sh           # core network: OSPF, reachability, paths, F1/F2 failover (~3 min; lab must be up)
tests/phase2.sh           # ThingsBoard in the lab (~3 min, restarts ThingsBoard once; RESTART=0 to skip)
tests/phase3.sh           # sites: switches, VLANs, sensors, back door, failover (~2 min)
```

## 10. Core routed network (Phase 1)

Six FRR routers and seven links, OSPF area 0. Configs live in `configs/frr/<router>/`
(`frr.conf`, `daemons` with `ospfd=yes`, `vtysh.conf`) and are bind-mounted by
`lab/iot.clab.yml`. Addressing and costs: `docs/design.md` (note: L5 cost is 25).

```bash
cd ~/iot-network-lab
docker pull quay.io/frrouting/frr:10.7.1
containerlab deploy -t lab/iot.clab.yml            # containers clab-iot-r-home ... clab-iot-r-cloud
sleep 10
docker exec clab-iot-r-isp1 vtysh -c "show ip ospf neighbor"   # 4 x Full/-
tests/phase1.sh                                    # expect "Phase 1: 28 passed, 0 failed"
```

After editing a router's `frr.conf`, redeploy the lab (simplest and repeatable):

```bash
containerlab destroy -t lab/iot.clab.yml --cleanup && containerlab deploy -t lab/iot.clab.yml
```

After a VM reboot Docker restarts the router containers (`restart=always`), but the
veth links between them are gone, so OSPF has no neighbours. Recreate the lab:
`containerlab deploy -t lab/iot.clab.yml --reconfigure`, then `lab/attach-thingsboard.sh`
(from Phase 2; see section 11 for the full start order).
Viewing the topology graph safely (localhost + SSH tunnel, never `0.0.0.0:50080`):
see `lab/README.md`.

## 11. ThingsBoard inside the lab (Phase 2)

ThingsBoard (Compose container `thingsboard`) is attached to r-cloud eth3 as a containerlab
`ext-container` node: eth1 = 10.100.0.10/24, one extra route 10.0.0.0/8 via 10.100.0.1.
Its default route stays on Docker's network, so PostgreSQL and host access are unchanged.
The tb-node image has no `ip` tool and runs as a non-root user, so the address and route are
set from outside by a short-lived netshoot container in ThingsBoard's network namespace
(`lab/attach-thingsboard.sh`); ThingsBoard gets no extra privileges.

Before using 10.0.0.0/8, check that no Docker network overlaps it:

```bash
for n in $(docker network ls -q); do docker network inspect -f '{{.Name}} {{range .IPAM.Config}}{{.Subnet}} {{end}}' $n; done
# 2026-12-20: bridge 172.17.0.0/16, thingsboard_default 172.18.0.0/16, clab 172.20.20.0/24 -> no overlap
```

**Start order (from scratch or after a VM reboot):**

```bash
cd ~/iot-network-lab
docker pull nicolaka/netshoot:v0.17
scripts/pki/pki.sh && scripts/pki/install_tb_tls.sh      # 0. certificates + ThingsBoard's TLS volume (Phase 6)
(cd thingsboard && docker compose up -d)                  # 1. ThingsBoard first
until [ "$(curl -s -o /dev/null -w '%{http_code}' http://localhost:8080)" = 200 ]; do sleep 5; done
for i in router:1.1 switch:1.1 attacker:1.1; do          # local images (Phase 5/6), only if missing
  docker image inspect iot-lab/$i >/dev/null 2>&1 || docker build -t iot-lab/$i images/${i%:*}
done
containerlab deploy -t lab/iot.clab.yml --reconfigure     # 2. lab (needs the running "thingsboard" container)
lab/attach-thingsboard.sh                                 # 3. address + route inside ThingsBoard
security/apply-state.sh                                   # 4. security measures from security/state.conf (Phase 5)
tests/run_all.sh                                          # optional: everything
```

**Recovery after ThingsBoard restarts or is recreated** (`docker restart thingsboard`,
`docker compose up -d` after a compose change, image upgrade): the restart gives it a new
network namespace, which deletes the veth pair (its eth1 and r-cloud's eth3). Run:

```bash
lab/attach-thingsboard.sh      # idempotent; prints "already present" for anything that exists
```

`containerlab destroy -t lab/iot.clab.yml --cleanup` leaves ThingsBoard running (ext-container
nodes are not managed by containerlab); it only removes eth1.

**Debug toolbox:** run netshoot inside any lab node's namespace, for one command:

```bash
docker run --rm --network container:clab-iot-r-cloud --cap-add NET_RAW nicolaka/netshoot:v0.17 tcpdump -i eth3 -nn
docker run --rm --network container:clab-iot-r-home nicolaka/netshoot:v0.17 nc -zv -w 3 10.100.0.10 1883
```

## 12. Site LANs: switches, VLANs, sensors (Phase 3)

The lab now has 27 nodes: 6 routers, 3 switches (`sw-home`, `sw-factory`, `sw-farm`) and 18
sensors, plus ThingsBoard attached. Design and MAC table: `docs/design.md`.

**Switch image** (needed before the first deploy, and after changing the Dockerfile):

```bash
cd ~/iot-network-lab
docker build -t iot-lab/switch:1.1 images/switch     # Alpine 3.22 + iproute2 + nftables
```

If you change `images/switch/Dockerfile`, bump the tag (1.2, …) in the Dockerfile comment,
`lab/iot.clab.yml` (group `switch`) and the image table above. The switches cannot install
anything at start-up because they have no network access outside the lab.

**Deploy / redeploy** (same start order as section 11):

```bash
(cd thingsboard && docker compose up -d)
containerlab deploy -t lab/iot.clab.yml --reconfigure
lab/attach-thingsboard.sh
tests/phase3.sh
```

**No management network.** Every lab node runs with `network-mode: none`: no eth0, no
management IP in `containerlab inspect`, no route to the host. Use `docker exec`:

```bash
docker exec -it clab-iot-r-home vtysh                 # router CLI
docker exec clab-iot-sw-home bridge vlan show         # switch VLAN table
docker exec clab-iot-home-lights ip addr show eth1    # a sensor
docker logs clab-iot-sw-home                          # what the switch start-up script did
```

containerlab prints "failed to disable TX checksum offload for eth0" for each node during
deploy. That is expected (there is no eth0) and harmless.

**Kernel module.** VLAN sub-interfaces need `8021q`. The kernel loads it automatically the
first time a router creates one (checked 2026-12-20); no sudo needed.

## 13. Sensors sending telemetry, devices and dashboards (Phase 4)

The sensors need their ThingsBoard devices and token files **before** the lab is deployed:
each sensor bind-mounts `sensors/tokens/<device>.token`, and a missing file would make
Docker create an empty directory in its place.

**Full start order** (from scratch or after a VM reboot):

```bash
cd ~/iot-network-lab
(cd thingsboard && docker compose up -d)                 # 1. ThingsBoard (wait for http://localhost:8080 = 200)
scripts/provision_tb.sh                                  # 2. profiles, devices, assets, tokens, dashboards (idempotent)
containerlab deploy -t lab/iot.clab.yml --reconfigure    # 3. the lab; sensors start sending by themselves
lab/attach-thingsboard.sh                                # 4. ThingsBoard's lab interface
security/apply-state.sh                                  # 5. security measures (section 14)
tests/phase4.sh                                          # ~13 min; FAILOVER=0 ~1 min; ONLY="f4" runs one test
```

Step 2 needs the tenant login in `.env` and `jq`. It prints one line per object (`ok`,
`created`, `updated`, `written`) and ends with `Done: N changes.`; a second run reports
`Done: 0 changes.` The token folder must be git-ignored first (it is, in `.gitignore`); the
script refuses to write tokens otherwise.

**Dashboards** are generated from `sensors/devices.conf` and `sensors/ranges.conf`:

```bash
python3 thingsboard/dashboards/build_dashboards.py   # rewrites thingsboard/dashboards/*.json
scripts/provision_tb.sh                              # imports changed files (sha256 in the description)
python3 tests/check_dashboards.py                    # (with .env loaded) every widget/alias/key resolves
```

**Changing sensor code** (`sensors/sensor.sh`, `lib.awk`, `types/*.awk`, `ranges.conf`):
the files are bind-mounted, but a running shell keeps the version it started with, so
redeploy (`containerlab deploy ... --reconfigure`, then `lab/attach-thingsboard.sh` and
`security/apply-state.sh`).

**Logs and hooks:**

```bash
docker logs --tail 20 clab-iot-home-temperature           # start, connect attempts, "MQTT connection up", exits
docker exec clab-iot-home-temperature sh -c 'echo "{\"temperature\": 35}" > /tmp/i && mv /tmp/i /tmp/inject.json'
docker exec clab-iot-home-temperature tail -n 3 /tmp/sensor.backlog   # last readings, with timestamps
docker exec clab-iot-home-humidity touch /tmp/pause       # stop sending (connection stays open)
docker exec clab-iot-home-humidity rm /tmp/pause          # resume
```

Tokens: never print them. To check that a sensor has one without showing it:
`test -s sensors/tokens/home-temperature.token && echo present`.

## 14. Network security measures (Phase 5)

**Once per machine.** Build the three local images and add the OSPF key to `.env` (the
command does not show the key):

```bash
for i in router:1.1 switch:1.1 attacker:1.1; do docker build -t iot-lab/$i images/${i%:*}; done   # tags since Phase 6
grep -q '^OSPF_AUTH_KEY=' .env || printf 'OSPF_AUTH_KEY=%s\n' "$(openssl rand -hex 16)" >> .env
```

After changing a Dockerfile: bump the tag in its comment, in `lab/iot.clab.yml` and in the
table in section 2, build, redeploy.

**After every deploy:** `lab/attach-thingsboard.sh`, then `security/apply-state.sh`. A deploy
starts with all measures off, except the dead VLAN and MSS clamping, which are part of the
deploy. After a ThingsBoard restart only the attach script is needed: the rules on r-cloud
name the interface and keep working when it comes back.

```bash
security/all.sh status                 # what is on now
security/vlan-acl.sh off               # one measure: on | off | status
security/apply-state.sh                # back to security/state.conf
security/apply-state.sh --check        # only compare
security/drop-log.sh all 20            # last 20 dropped packets per router
security/drop-log.sh -f r-cloud        # follow
demos/run_all.sh --quiet               # all 10 demos; demos/05-rogue-router.sh runs one, with narration
```

**Changing a rule:** edit the file in `configs/security/`, then switch the measure off and on
(a running measure keeps the rules it was loaded with).

**Changing the OSPF key:** change it in `.env`, then `security/ospf-auth.sh off` and `on`.

**Not saved on purpose:** never run `write memory` in vtysh while ospf-auth is on. It would
write the key into the bind-mounted `configs/frr/<router>/frr.conf`, which is in git.

**Host and Tailscale access** to ThingsBoard (8080) is not changed by any measure: it does
not pass r-cloud. No host port was opened, and the host firewall is untouched.

---

## 15. Encryption: MQTT over TLS, X.509, WireGuard (Phase 6)

**Once per machine** (after section 14; nothing here needs sudo, no port is published):

```bash
scripts/pki/pki.sh                  # lab CA, ThingsBoard + 18 sensor certificates in pki/ (git-ignored)
scripts/pki/install_tb_tls.sh       # certificate + key into the Docker volume tb-mqtt-tls (owner 799, key 600)
(cd thingsboard && docker compose up -d)     # the compose file enables the 8883 listener
lab/attach-thingsboard.sh && security/apply-state.sh
containerlab deploy -t lab/iot.clab.yml --reconfigure && lab/attach-thingsboard.sh && security/apply-state.sh
```

The compose file refers to the volume as `external`: `docker compose up` fails with a clear
message if `install_tb_tls.sh` has not run. WireGuard keys are made by
`security/wireguard.sh on` on first use (`secrets/wireguard/`, git-ignored, mode 600). The
host kernel's WireGuard module is used; it loads by itself on Ubuntu 24.04.

**Start order** (with Phase 6): ThingsBoard → deploy → `lab/attach-thingsboard.sh` →
`security/apply-state.sh`. After a ThingsBoard restart: attach, then apply-state (it changes
nothing if all is in place).

```bash
security/all.sh status encryption      # mqtt-tls, x509, wireguard
security/x509.sh off                   # back to tokens (same values); mqtt-tls stays on
security/mqtt-tls.sh off               # plain MQTT (switches x509 off first)
scripts/pki/pki.sh list                # certificates, serials, expiry
demos/run_all.sh --quiet 11 12 14      # the three encryption demos
```

**Certificates**
- New sensor: add it to `sensors/devices.conf` as before, then `scripts/pki/pki.sh sensor
  <name>` (also done by a plain `scripts/pki/pki.sh`), redeploy (the topology needs the new
  sensor's bind) and `security/x509.sh on` (gives the new device its certificate).
- Renew (same key, new expiry): `scripts/pki/pki.sh renew <name>` then `security/x509.sh refresh`.
- Key lost or stolen: `scripts/pki/pki.sh rekey <name>` then `security/x509.sh refresh`. The
  old certificate stops working at once, because ThingsBoard knows only the new one.
- Revoke (take a sensor out): `scripts/pki/pki.sh revoke <name>` (deletes key and certificate,
  notes the serial in `pki/revoked.txt`) and give the device other credentials or delete it
  in ThingsBoard (`docs/thingsboard-guide.md`, 6.7). ThingsBoard has no revocation list.
- Server certificate (expires 2028-12-19): delete `pki/server/server.crt`, run
  `scripts/pki/pki.sh` and `scripts/pki/install_tb_tls.sh`. ThingsBoard watches the two files
  and reloads them; restart it if in doubt (then attach and apply-state).

**Tests with another wanted state:** `IOT_STATE_CONF=<file> security/apply-state.sh` uses
that file instead of `security/state.conf` (`tests/phase5.sh` does this to keep the Phase 6
measures off).

**Captures** from the demos are in `demos/captures/` (git-ignored). The "before" captures
contain access tokens: never commit or share them; delete them when not needed
(`rm demos/captures/*.pcap`).

## 16. Application layer: ThingsBoard settings, port isolation (Phase 7)

Nothing to install. Everything is made by scripts through the ThingsBoard REST API (tenant
and system administrator logins from `.env`) and on the switches. After section 15:

```bash
scripts/tb_cleanup_demo.sh          # once: removes the unused demo data (back up first, guide 3.8)
security/apply-state.sh             # turns the five Phase 7 measures on (state.conf: on)
scripts/tb_test_user.sh             # only for demo 19 (lockout test account)
```

`tb-customers on` writes the three customer users' passwords into `.env` the first time
(`TB_HOME_USER_PASSWORD`, `TB_FACTORY_USER_PASSWORD`, `TB_FARM_USER_PASSWORD`; never printed;
placeholders in `.env.example`). `scripts/tb_test_user.sh` adds `TB_LOCKOUT_TEST_PASSWORD`.
On a new machine with an existing `.env`, the same passwords are used.

The sensors need the Phase 7 `sensors/sensor.sh` (paced backlog resend): redeploy once after
pulling it (`containerlab deploy -t lab/iot.clab.yml --reconfigure`, attach, apply-state).

```bash
security/all.sh status application     # port-isolation, tb-customers, tb-rate-limits, tb-alarms, login-lockout
security/tb-alarms.sh on               # after editing configs/thingsboard/alarm-rules.json
security/login-lockout.sh unlock home-user@lab.local
security/revoke.sh home-lights [restore|status]
security/quarantine.sh home-lights on|off|status;  security/quarantine.sh list
demos/run_all.sh --quiet 13 15 16 17 18 19 20
```

**Start order** (unchanged): ThingsBoard → deploy → `lab/attach-thingsboard.sh` →
`security/apply-state.sh`. After a ThingsBoard restart: attach, then apply-state. The
ThingsBoard settings survive restarts (they are in the database); port isolation is lost
with a redeploy and comes back with apply-state. A quarantine ends with a redeploy; a revoke
does not (`secrets/revoked.list`).

**Tests with another wanted state:** `tests/phase5.sh` keeps the Phase 6 and 7 measures off,
`tests/phase6.sh` the Phase 7 measures (`IOT_STATE_CONF`, `state_with_off` in `security/lib.sh`).
