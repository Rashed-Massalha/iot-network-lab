# Problems log

Newest first. Each entry: symptoms, cause, fix, verification.

---

## [2026-12-20] OSPF authentication only on router links would not stop the rogue router (plan corrected)

**Symptoms:** The Phase 5 plan puts OSPF authentication on "all router-to-router links", but demo 05 expects authentication alone to refuse the rogue router. The rogue sits in a sensor VLAN, so it talks to r-home over a VLAN interface, not a router link.
**Cause:** Authentication is set per interface. An interface without it accepts unsigned hellos.
**Fix:** `security/ospf-auth.sh` also signs the three VLAN interfaces of each site router. They are passive anyway when ospf-passive is on; with it off, authentication is what keeps a rogue out.
**Verification:** `demos/05-rogue-router.sh`: with only auth on, both sides send hellos but r-home forms no adjacency.

## [2026-12-20] A rogue /32 route hijacks all three sites, not only Home

**Symptoms:** The plan says the rogue router hijacks "Home's MQTT traffic". In demo 05 r-isp1 and even r-cloud also route 10.100.0.10 toward r-home.
**Cause:** OSPF floods the rogue's route to every router in area 0, and a /32 beats r-cloud's own connected /24. Factory's and Farm's MQTT packets then go to r-home, where site isolation drops them (with it off they would reach the rogue too).
**Fix:** None needed: ospf-auth and ospf-passive both prevent it. The demo shows the routes of r-home, r-isp1 and r-cloud. No reading is lost: the sensors resend their backlog afterwards.
**Verification:** `demos/05-rogue-router.sh`.

## [2026-12-20] Drop logging: the kernel log does not work inside the routers

**Symptoms:** nftables `log` rules without a group write nothing when used in a container.
**Cause:** `net.netfilter.nf_log_all_netns = 0` on the VM: the kernel accepts syslog-style logging only in the host's own network namespace. Changing that would need sudo and would mix the lab's lines into the VM's kernel log.
**Fix:** Rules log to NFLOG group 5, and ulogd in each router writes `/var/log/iot-drops.log` (size limited to about 10 MB by `drop-logger.sh`). Read with `security/drop-log.sh`.
**Verification:** `demos/10-drop-log.sh`.

## [2026-12-20] The lab links have MTU 9500, so MSS clamping changes nothing yet

**Symptoms:** The MSS seen on r-cloud eth3 is 9460, in both directions.
**Cause:** containerlab gives its veth links MTU 9500. Clamping lowers the MSS only to what the outgoing link carries, and every link carries 9500.
**Fix:** None needed now. The test lowers L1 to MTU 1400 for a moment and checks that r-home clamps the sensor's MSS to 1360 and that a 6000-byte message still arrives. It also showed that FRR resets an OSPF adjacency when an interface MTU changes (L1 was back after about 6 s). The clamp matters from Phase 6, when the WireGuard tunnel reduces the MTU.
**Verification:** `tests/phase5.sh` test 6.

## [2026-12-20] Smaller problems while building Phase 5

- `pkill -f drop-logger.sh` inside `sh -c "..."` killed its own shell (the pattern is in its command line), so drop-logging never started. Fixed with the pattern `[d]rop-logger.sh`.
- The rogue router's `log file` line failed (no permission) and FRR stopped reading the rest of its config, so the fake /32 was never announced. The line was removed, and the address is added with `ip` as well.
- nftables does not accept `counter; }` on one line in a chain written inline; demo 09's counter table is now written over several lines.
- Test 7 first measured an outage while switching auth that came from test 6 (the MTU reset above). BusyBox `ping` also exits at the first "Network unreachable". Test 7 now uses one ping per 0.1 s and waits for working routes first.

## [2026-12-20] The pause/keepalive test was too short to prove its answer

**Symptoms:** The first version of the Phase 4 pause test reported a "data gap 5.0 s" for a sensor that had been paused for over a minute.
**Cause:** Two test mistakes. The gap window started at the pause, so it only saw the readings after it. And ThingsBoard looks for inactive devices only every 60 s (`DEFAULT_STATE_CHECK_INTERVAL`), so a pause of about 75 s could fall between two checks.
**Fix:** The window starts 10 s before the pause, the pause lasts 130 s (two checks), and the test also prints how old `lastActivityTime` is.
**Verification:** `tests/phase4.sh` test 7 K.

## [2026-12-20] Delayed QoS 1 readings were acknowledged but mostly not stored (FIXED)

**Symptoms:** After a Home outage (F3a 15 s, F3b 90 s) the waiting readings arrived together and ThingsBoard acknowledged them, but only 2-3 appeared in the timeseries (F3a capture: 4 PUBLISH, 4 PUBACKs, 2 stored). The stored Home data had gaps of about 26-28 s and 100-103 s.
**Cause:** Two separate losses. (1) The sensors sent no timestamp, so ThingsBoard stamped each reading on arrival. Readings processed in the same millisecond got the same timestamp, and ThingsBoard keeps one value per key and timestamp. (2) When `sensor.sh` stops mosquitto_pub after a lost connection (entry below), the messages waiting inside it are gone.
**Fix:** (User decision: client timestamps.) Messages are now `{"ts": <ms>, "values": {...}}` with the time of measurement. Each reading is also kept in a small backlog file that a new mosquitto_pub resends first; duplicates overwrite themselves because they have the same timestamp. Readings continue on schedule while disconnected. Details: `docs/design.md`, "Timestamps and backlog".
**Verification:** `tests/phase4.sh` F3a, F3b and F4 check that the stored data of the affected sensors has no gap over 7 s across the outage.

## [2026-12-20] mosquitto_pub reconnects by itself, bypassing the random delay (FIXED)

**Symptoms:** The Phase 4 prompt expected that in F3b (L1 down 90 s) "mosquitto_pub exits; the loop retries". In the first full test run no `mosquitto_pub exited` line appeared, ThingsBoard's `lastConnectTime` of the Home devices changed at the restore, and in F4 (ThingsBoard restart) all 18 sensors reconnected within the same second (first readings at +0.7 s after the attach for every device, 0 retry delays logged).
**Cause:** `mosquitto_pub -l` runs libmosquitto's network loop in a background thread, which reconnects by itself about once per second, without exiting and without any random delay. Capture in F3b: at about 55 s the client gave up on the silent connection (no PINGRESP within the keepalive), sent FIN, and opened a new connection after the restore, resending its queued messages. ThingsBoard itself does not drop the session: its `transport.sessions.inactivity_timeout` is 600 s and it does not enforce the MQTT keepalive. mosquitto_pub exits by itself only when it cannot connect at all.
**Fix:** `sensor.sh` watches the TCP connection at every reading. When the established connection is gone it logs "MQTT connection lost" and stops mosquitto_pub (its PID is recorded through a small `sh -c 'echo $$ …; exec mosquitto_pub'` wrapper). The generator waits in 1 s steps and leaves as soon as mosquitto_pub has exited, so the outer loop's random 2–5 s delay applies to every reconnect. It also logs every new connection ("MQTT connection up"). Messages waiting inside the stopped mosquitto_pub are covered by the backlog (entry above).
**Verification:** `tests/phase4.sh` F4: retry delays between 2 and 5 s logged for all sensors, new connections spread over several seconds; F3b: new mosquitto_pub processes for the 6 Home sensors only.

## [2026-12-20] First connect attempt after a deploy fails with "Error: Bad file descriptor"

**Symptoms:** Each sensor logs `Error: Bad file descriptor` and `mosquitto_pub exited with code 1` once or twice right after `containerlab deploy`.
**Cause:** The sensors start before OSPF has converged and before `lab/attach-thingsboard.sh` has run, so 10.100.0.10 is unreachable. mosquitto_pub reports a failed TCP connect with this misleading text (same message for an unreachable or non-existent broker address, tested).
**Fix:** None needed: this is exactly what the outer restart loop is for; the next attempt 2–5 s later succeeds.
**Verification:** `docker logs clab-iot-home-temperature`: attempt 2 or 3 is followed by "MQTT connection up".

## [2026-12-20] Generated values started at the bottom of their range

**Symptoms:** In the generator check every first `temperature` was 19.0 (the range minimum); other keys also started at a range edge.
**Cause:** A BusyBox awk difference. In `S[k] = walk(num(k, t), …)` BusyBox creates the (empty) element `S[k]` before it evaluates the right-hand side, so `num()`'s check `(k in S)` was already true and returned 0, which `walk()` clamped to the minimum. GNU awk / mawk say "absent" here; BusyBox says "present" (tested both). (An intermediate guess of a nested-function-call bug was wrong; the test result 19 for `g(f(1), 10, f(k)+1)` was correct.)
**Fix:** `num()` in `sensors/lib.awk` treats an empty value as missing.
**Verification:** 18 generators × 720 readings: first values near their targets, 0 of all readings out of range, energy monotonic.

## [2026-12-20] Changed sensor scripts are not picked up by running sensors

**Symptoms:** After copying a new `sensors/sensor.sh` to the server, the running sensors kept the old behaviour.
**Cause:** A running `sh` keeps the script it started with (the main loop is already parsed), and a single-file bind mount keeps pointing at the old file once an editor or `tar` replaces it with a new file.
**Fix:** Redeploy after changing sensor code (`containerlab deploy … --reconfigure`, then `lab/attach-thingsboard.sh`). Documented in `docs/deployment.md` section 13.
**Verification:** After the redeploy every sensor log shows the new "MQTT connection up" lines.

## [2026-12-20] Router failover tests reported 17-27 s outages after removing management

**Symptoms:** First full `tests/run_all.sh` with the Phase 3 lab: Phase 1 F1 (link down) "longest outage 27.0 s; lost 135 of 150" and Phase 2 test 9 "outage 17.0 s (lost 85 of 100)". Phase 3's failover from a sensor in the same run: 0.2 s.
**Cause:** A measurement artefact. Both tests ping from the router itself with BusyBox `ping`. When L2 goes down, the kernel removes the route via eth1 a moment before OSPF installs the new one via eth2. Until Phase 3 the router's management default route covered that gap. Now there is no route at all, so `sendto` fails with "Network unreachable", and **BusyBox ping exits** on a send error. 27 s and 17 s are simply the rest of each ping run after the link went down at 3 s (30 - 3 and 20 - 3). The sensor's test was unaffected because the sensor always has a default route.
**Fix:** The router-sourced failover pings (`tests/phase1.sh`, `tests/phase2.sh` test 9) now use iputils `ping` from netshoot joined to the router's namespace. It keeps going after a send error and counts it as a lost packet. Same 0.2 s interval and source loopback; the parser shifts iputils' `icmp_seq` (starts at 1) to 0.
**Verification:** Manual run with L2 down for 4 s: BusyBox ping died after 10 replies ("ping: sendto: Network unreachable"); iputils ping got 40/40. Full `tests/run_all.sh`: all suites PASS (F1/F2 link down 0.0 s, Phase 2 failover 0.0 s).

## [2026-12-20] Management network 'clab' no longer exists

**Symptoms:** `tests/phase2.sh` INFO probes showed `service "host-published" unknown`: the management gateway address was empty.
**Cause:** The tests read the gateway from `docker network inspect clab`. The network did not exist at that moment: `containerlab deploy` creates it (empty, since every node is on `network-mode: none`), but the base smoke-test lab, which uses the same network, removes it when it is destroyed earlier in `tests/run_all.sh`. (Corrected after the reboot recovery: the first version of this entry said containerlab no longer creates it.)
**Fix:** Both tests fall back to containerlab's default gateway 172.20.20.1. `tests/phase3.sh` test 9 now also checks, as its own PASS/FAIL line, that the network is absent or has no containers.
**Verification:** `docker network ls`: bridge, host, none, thingsboard_default. Test 9 passes with real targets.

## [2026-12-20] Phase 2 database-privacy test after removing router management

**Symptoms:** Expected, not an error: with `network-mode: none` on the routers, `ping` from r-home to PostgreSQL's Docker IP no longer sends packets ("Network unreachable"), while `tests/phase2.sh` test 8 looked for "0 received".
**Cause:** Phase 2 measured a router that still had a management default route. Phase 3 removed every route out of the lab.
**Fix:** Test 8 accepts "0 received" or "unreachable"; the management-path INFO probes now all fail, as intended.
**Verification:** `tests/run_all.sh`: phase2.sh 64/64 with the Phase 3 lab.

## [2026-12-20] "failed to disable TX checksum offload for eth0" during deploy

**Symptoms:** `containerlab deploy` prints this INFO line once per node from Phase 3 on.
**Cause:** containerlab tries to tune the management interface eth0, which no longer exists with `network-mode: none`.
**Fix:** None needed; harmless. Data links are created normally (29 links).
**Verification:** `tests/phase3.sh` test 2 (only lo + data interfaces) and tests 4–8 pass.

## [2026-12-20] Sensor probes to the host "time out" instead of "Network unreachable"

**Symptoms:** In the back-door test, some probes from a sensor to the host's Tailscale IP timed out, although r-home has no route for it.
**Cause:** r-home does answer with ICMP "network unreachable", but Linux rate-limits ICMP error messages (`net.ipv4.icmp_ratelimit` = 1000 ms). After a burst of probes some errors are suppressed, so the client just waits.
**Fix:** None needed: the packets are dropped at r-home either way. The test only fails if something answers.
**Verification:** The same ping on its own after a pause shows `0 received, +2 errors`; `ip route get <TAILSCALE_IP>` on r-home: "Network unreachable".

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
