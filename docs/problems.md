# Problems log

Newest first. Each entry: symptoms, cause, fix, verification.

---

## [2026-12-20] attach-thingsboard.sh failed after a "quieter logs" edit

**Symptoms:** In the final `tests/run_all.sh`, test 10 failed: after the ThingsBoard restart, `lab/attach-thingsboard.sh` exited 1 with `Invalid level: "warning"`, so tests 3-7 failed in the re-run (24 FAILs).
**Cause:** I had added `--log-level warning` to `containerlab tools veth create`. containerlab 0.83.0 rejects that value. The earlier full run passed because it used the script before that edit.
**Fix:** Removed the flag. The script now captures containerlab's output and prints it only when the veth creation fails.
**Verification:** The script ran on the detached state (link created, address and route added, check OK) and again (all "already present"). The full `tests/run_all.sh` passed afterwards.

## [2026-12-20] tb-node image cannot configure its own lab interface

**Symptoms:** Phase 2 plan option (a) (`cap_add: NET_ADMIN` on ThingsBoard, then `ip addr add` inside it) is not possible: `docker exec thingsboard sh -c 'command -v ip'` finds nothing; `id` shows uid 799 (thingsboard), not root.
**Cause:** The official tb-node 4.3.1.9 image (Debian 13) ships without iproute2 and runs as a non-root user; NET_ADMIN alone would not help a non-root process without the tool.
**Fix:** Option (b): `lab/attach-thingsboard.sh` runs a short-lived `nicolaka/netshoot:v0.17` container with `--network container:thingsboard --cap-add NET_ADMIN` to set the address and route. ThingsBoard itself is unchanged and unprivileged.
**Verification:** `docker run --rm --network container:thingsboard nicolaka/netshoot:v0.17 ip -br -4 addr` shows `eth1 … 10.100.0.10/24`; `tests/phase2.sh` test 3 PASS.

## [2026-12-20] Wait loop aborted while ThingsBoard was being recreated

**Symptoms:** After `docker compose up -d` (container rename), the command that waited for HTTP 200 exited with code 56 and printed nothing more.
**Cause:** The wait loop ran under `set -e`; while ThingsBoard was starting, `curl` got a connection reset (exit 56) and `set -e` ended the whole script. ThingsBoard was fine.
**Fix:** Run wait loops without `set -e` (or `curl ... || true`). `tests/phase2.sh` and the deployment guide use a loop that tolerates curl errors.
**Verification:** Re-ran the loop: HTTP 200 after ~35 s; data fingerprints identical before and after.

## [2026-12-20] F2: Home rerouted through the Factory site router, not over the L5 backup (FIXED)

**Symptoms:** `tests/phase1.sh` test 6. With L6 (r-isp1 – r-cloud) down, traceroute from r-home's loopback to r-cloud's loopback showed `10.0.0.2 10.0.0.5 10.0.0.10 10.255.0.21` (r-isp1 → **r-factory** → r-isp2 → r-cloud) instead of the planned `10.0.0.2 10.0.0.18 10.255.0.21` (over the L5 backup). Same in "link down" and "silent" mode. Connectivity itself survived.
**Cause:** Design, not configuration. Factory is dual-homed, so OSPF sees it as a path between the two ISPs: r-isp1 → r-factory → r-isp2 = L2 (10) + L3 (20) = **30**, cheaper than the backup link L5 = **100**. Full paths: via Factory 10+10+20+10 = 50, via L5 10+100+10 = 120. A customer site became transit for other sites (and from Phase 5 that traffic would hit Factory's firewall).
**Fix:** Decided with the user: L5 cost 100 → **25** (`ip ospf cost 25` on eth3 in `configs/frr/r-isp1/frr.conf` and `configs/frr/r-isp2/frr.conf`; `docs/design.md` updated). Backup path now 10+25+10 = 45 < 50; every normal path still wins over L5 (for example ISP 1 → cloud: 10 vs 35).
**Verification:** redeployed the lab, `docker exec clab-iot-r-isp1 vtysh -c "show ip ospf interface eth3"` shows `Cost: 25`; `tests/run_all.sh` → Phase 1 28/28, F2 path `10.0.0.2 10.0.0.18 10.255.0.21`. Manual check: with L7 down Farm also uses L5 (`10.0.0.14 10.0.0.17 10.255.0.21`).

## [2026-12-20] Phase 1 test checked the restored path too early (FIXED)

**Symptoms:** First run of `tests/phase1.sh`: "F2 (link down): path after restore … expected 10.0.0.2 10.255.0.21" although the link was back up and OSPF FULL.
**Cause:** The test waited a fixed 2 s after the adjacency came back. After several topology changes FRR's SPF throttling (back-off up to 5 s by default) delays the recalculation, so the old path was still installed.
**Fix:** The test now polls the path for up to 15 s (`wait_path` in `tests/phase1.sh`).
**Verification:** second run: all "path back to normal" checks PASS.

## [2026-12-20] `ip -br addr` fails inside the Alpine lab nodes

**Symptoms:** `docker exec clab-smoke-test-n1 ip -br addr show eth1` printed the BusyBox `ip` usage text instead of the addresses.
**Cause:** Alpine's `ip` is the BusyBox applet, which does not support the `-br` (brief) option of iproute2.
**Fix:** Use the plain form: `docker exec clab-smoke-test-n1 ip -4 addr show eth1`.
(Alternatively install iproute2 in the node with `apk add iproute2`.)
**Verification:** shows `inet 10.0.0.1/30 scope global eth1` on n1 and `inet 10.0.0.2/30` on n2.

## [2026-12-20] Docker and containerlab missing; sudo needs a password

**Symptoms:** `docker: command not found`, `containerlab: command not found`; `sudo -n true` → `sudo: a password is required`, so the automated setup could not install them.
**Cause:** Fresh Ubuntu Server install; user `cloudstudent` has sudo rights but with a password.
**Fix:** Install script `scripts/install_base.sh` run by the user interactively:
`ssh -t <VM_USER>@<VM_IP> "sudo bash ~/iot-network-lab/scripts/install_base.sh"`. It also adds the user to `docker` and `clab_admins`, so later steps need no sudo.
**Verification:** in a new SSH session `id` lists `docker` and `clab_admins`; `docker run --rm hello-world` works without sudo; `containerlab version` shows 0.83.0.

## [2026-12-20] SSH to the VM: "Permission denied (publickey,password)"

**Symptoms:** `ssh -o BatchMode=yes <VM_USER>@<VM_IP>` → `Permission denied (publickey,password)`.
**Cause:** Only password login was set up; the PC's SSH public key was not in `~/.ssh/authorized_keys` on the VM (automation cannot type passwords).
**Fix:** Add the PC's public key once (enter the VM password manually):
`ssh <VM_USER>@<VM_IP> "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '<YOUR_PUBLIC_KEY>' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"`
**Verification:** `ssh -o BatchMode=yes <VM_USER>@<VM_IP> hostname` prints the hostname without a prompt.

## [2026-12-20] SSH to the VM times out

**Symptoms:** `ssh: connect to host <VM_IP> port 22: Connection timed out`; `Test-NetConnection <VM_IP> -Port 22` → `TcpTestSucceeded: False`.
**Cause:** `<VM_IP>` is a Tailscale (100.x) address; Tailscale on the PC was installed but stopped (`tailscale status` → "Tailscale is stopped").
**Fix:** Start Tailscale on the PC and log in to the same tailnet as the VM.
**Verification:** `tailscale ping <VM_IP>` returns pong; SSH connects.
