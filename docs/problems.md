# Problems log

Newest first. Each entry: symptoms, cause, fix, verification.

---

## [2026-12-20] F2: Home reroutes through the Factory site router, not over the L5 backup (OPEN)

**Symptoms:** `tests/phase1.sh` test 6. With L6 (r-isp1 – r-cloud) down, traceroute from r-home's loopback to r-cloud's loopback shows `10.0.0.2 10.0.0.5 10.0.0.10 10.255.0.21` (r-isp1 → **r-factory** → r-isp2 → r-cloud) instead of the planned `10.0.0.2 10.0.0.18 10.255.0.21` (r-isp1 → L5 backup → r-isp2 → r-cloud). Same in "link down" and "silent" mode. Connectivity itself survives (outage 0.2 s / 3.6 s).
**Cause:** Design, not configuration. Factory is dual-homed, so OSPF sees it as a path between the two ISPs. From r-isp1 to r-isp2: via r-factory = L2 (10) + L3 (20) = **30**; via the backup link L5 = **100**. OSPF always takes the cheapest path, so Home's traffic transits the Factory site. Full path costs: via Factory 10+10+20+10 = 50, via L5 10+100+10 = 120.
**Fix:** Not applied — needs a design decision (see `docs/phases/phase-01-core-network.md`, open issues). Candidate: lower the L5 cost below 30 (for example 25), so the backup link is cheaper than transiting Factory but still more expensive than every normal path.
**Verification (once fixed):** `tests/phase1.sh` test 6 shows `10.0.0.2 10.0.0.18 10.255.0.21` during the failure.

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
