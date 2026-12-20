# Problems log

Newest first. Each entry: symptoms, cause, fix, verification.

---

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
