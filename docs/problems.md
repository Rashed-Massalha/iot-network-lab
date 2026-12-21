# Problems log

Newest first. Each entry: symptoms, cause, fix, verification.

---

## [2026-12-21] First full Phase 7 test run: 7 failures, all in test code (FIXED)

**Symptoms:** `tests/run_all.sh`: Phase 4 38/39 (dashboard check crashed: `KeyError: 'entityNameFilter'`); Phase 7 74/80: demos 13, 15, 16, 17 (`./lib7.sh: No such file or directory`), demo 03 ("BEFORE: yes no yes"), demo 05 (no Home reading in a 12 s window).
**Causes and fixes:**
- `tests/check_dashboards.py` only knew name filters; the new overview alarm table selects devices by type. It now resolves device-type filters too.
- `demos/run_all.sh` starts the demos from `demos/` as `./NN-….sh`; `lib.sh` changes to the project folder first, so `$(dirname "$0")/lib7.sh` pointed to the wrong place. The demos now load `$PROJECT_DIR/demos/lib7.sh`. The earlier standalone runs (`bash demos/NN-….sh`) had hidden this.
- Demo 03 expects the stranger on the spare port to reach the power meter before dead-vlan is on; port isolation (Phase 7) now blocks that. The demo switches port isolation off for its "before" step.
- Demo 05: passed in all 3 runs since; not reproduced.
- Demo 10 (in the rerun): the flood took 13 s on the busy server, so 154 log lines were within the 10 lines/s + 20 burst limit but above the fixed bound of 150. The bound now follows the measured flood time.
- Demo 13 (found in the rerun): after the quarantine the light's own kernel can still list a dead connection as ESTABLISHED (the routers drop its packets silently). The check now looks at ThingsBoard's connections from the light's address.
**Verification:** `ONLY=provisioning tests/phase4.sh`, `ONLY="demos7 demos_old" tests/phase7.sh`; demo 13 twice through `demos/run_all.sh`.

## [2026-12-21] Demo 17: the flood and the real light kept logging each other out (FIXED in the demo)

**Symptoms:** First run of demo 17 with no ThingsBoard limit: only 1120 of 2000 flood messages stored; the flood's `mosquitto_pub` never finished; the light's log showed "MQTT connection up" with a new port every 5 s; many TIME_WAIT connections in the light's network namespace.
**Cause:** ThingsBoard allows one MQTT session per device (`actors.max_concurrent_sessions_per_device` = 1 in `thingsboard.yml`, default). The flood logged in with the light's own certificate while the real light was connected: each new login closed the other session, both reconnected, and so on.
**Fix:** The demo freezes the light's own `mosquitto_pub` (SIGSTOP) during the flood, so the flood is the light's only session, as it would be if the attacker's program had replaced the light's software; it thaws it afterwards (the light reconnects and resends). Documented as a finding: a stolen credential cannot be used next to the real device without kicking it off.
**Verification:** demo 17: 2000 of 2000 stored with no limit; with the limit 21 stored and the session closed; the light delivers again 6 s after the thaw.

## [2026-12-21] Demo 17 hung after the flood (FIXED)

**Symptoms:** The demo did not end; `timeout 60 docker run …` was still running minutes later.
**Cause:** `timeout` sends SIGTERM to the `docker run` client, which passes it to the container, where `sh` runs as process 1 and ignores SIGTERM; nothing sent SIGKILL.
**Fix:** `docker run --init` (a small init as process 1 that forwards signals), `timeout -k 5`, a fixed container name and `docker rm -f` in the demo's cleanup.
**Verification:** demo 17 finishes in about 50 s.

## [2026-12-21] Lockout came one wrong password later than expected (FIXED in demo and docs)

**Symptoms:** Demo 19: after 5 wrong passwords, with "Maximum number of failed login attempts" = 5, the right password still logged in.
**Cause:** ThingsBoard locks when the number of failed attempts goes *above* the setting, so 5 wrong passwords are allowed and the 6th locks (measured with the test account: 5 wrong → right works, 6 wrong → "User account is not active").
**Fix:** The setting stays 5 (as the UI label reads); demo 19, `security/login-lockout.sh` and the ThingsBoard guide say "the 6th wrong password locks".
**Verification:** demo 19: 6 wrong → the right password is refused (HTTP 401 "User account is not active"); after `login-lockout.sh unlock` → 200.

## [2026-12-21] `provision_tb.sh` would have removed the dashboards' customer assignment (FIXED)

**Symptoms:** Found while reading the code: when a dashboard JSON changes, `provision_tb.sh` saves the dashboard from the file plus id and version only.
**Cause:** The saved body has no `assignedCustomers`, so the update would unassign the site dashboard from its customer, silently undoing `security/tb-customers.sh`.
**Fix:** The update copies `assignedCustomers` from the current dashboard.
**Verification:** with tb-customers on, the Home dashboard's description was changed by hand, `provision_tb.sh` updated it, and it was still assigned to `Home`.

## [2026-12-21] Rate-limit and lockout scripts could not log in as system administrator (FIXED)

**Symptoms:** `security/all.sh status`: `TB_SYSADMIN_USERNAME: unbound variable`, then "cannot log in as system administrator".
**Cause:** `.env` has only `TB_SYSADMIN_PASSWORD`; the user name was never stored (Phase 0 used the default address).
**Fix:** `tb_sys_login` uses `${TB_SYSADMIN_USERNAME:-sysadmin@thingsboard.org}`.
**Verification:** `security/tb-rate-limits.sh status` and `security/login-lockout.sh status` answer.

## [2026-12-21] ThingsBoard passwords were visible in the process list (FIXED)

**Symptoms:** Found while reviewing for Phase 7: `tb_login` (and `change_tb_passwords.sh`, `tests/phase0.sh`, the new demos) built the login JSON with `jq --arg p "$PASSWORD"` and sent it with `curl -d "$body"`. For the moment those commands run, the password is in their command line, which every user of the VM can read (`ps`).
**Cause:** Command-line arguments are public on Linux; environment variables and stdin are not.
**Fix:** The password goes to `jq` through an environment variable (`JQ_P="$pw" jq … env.JQ_P`) and the JSON to `curl` on stdin (`--data-binary @-`). The VM has one user, so nothing was exposed in practice.
**Verification:** `grep -rn -- '--arg p ' scripts security demos tests` finds only profile ids; Phase 0 and Phase 7 tests log in as before.

## [2026-12-21] A revoke would have been undone by the next `apply-state.sh` (FIXED before it happened)

**Symptoms:** Found in the design: `security/apply-state.sh` runs `x509.sh on` after every redeploy, which gives every sensor its certificate again, including a revoked one.
**Fix:** `security/revoke.sh` lists the device in the git-ignored `secrets/revoked.list`; `x509.sh` skips listed devices until `revoke.sh <device> restore`.
**Verification:** demo 13 (revoke, then restore).

## [2026-12-21] A customer user can read its own devices' credentials (OPEN, ThingsBoard behaviour)

**Symptoms:** Demo 15: `home-user@lab.local` gets HTTP 200 for `GET /api/device/{id}/credentials` of a Home device (changing them is denied, 403).
**Cause:** ThingsBoard CE gives customer users read access to the credentials of their devices; there is no switch for it.
**Impact:** With x509 on (the project default) the credentials are the devices' public certificates: nothing secret. With x509 off they would be the access tokens, so a site user could log in as one of their own devices.
**Workaround:** keep x509 on; ThingsBoard PE has finer roles.

## [2026-12-21] "Energy counter going backwards" is not an alarm rule (OPEN, change from the plan)

**Symptoms:** The plan asked for an "Invalid data" alarm when the energy counter decreases.
**Cause:** A ThingsBoard alarm rule (simple condition) compares a value with fixed numbers, not with the previous reading. That needs a script: a calculated field of type *script* (TBEL code with the previous value as an argument) feeding a rule, or a script node in the rule chain. Left out to keep all 41 rules plain, readable conditions; a possible later addition.
**What is done:** "Invalid data" catches a negative energy value and the other impossible values (humidity above 100, negative flow, and so on).

## [2026-12-21] ThingsBoard did not start with the TLS volume mounted at `/config/mqtt-tls` (FIXED)

**Symptoms:** After `docker compose up -d` the container kept restarting; the log said `Could not open URL [file:/config/logback.xml]`.
**Cause:** The tb-node image has no `/config`; its start script uses `/config/logback.xml` and `/config/thingsboard.conf` when `/config` exists. Mounting the volume below it created an empty `/config`.
**Fix:** Mount the volume at `/etc/iot-tls` (`MQTT_SSL_PEM_CERT` / `_KEY` point there).
**Verification:** ThingsBoard logs `Registered certificate watcher: MQTT SSL Credentials -> [/etc/iot-tls/server.crt, /etc/iot-tls/server.key]`; port 8883 listens; test 3 of `tests/phase6.sh`.

## [2026-12-21] WireGuard tunnels dead after the first start: roaming learned interface addresses (FIXED)

**Symptoms:** Right after `security/wireguard.sh on` the tunnels had handshakes, then only one site worked; pings to ThingsBoard left `r-home wg0` but never arrived; r-cloud's drop log showed `wireguard/wg` drops from 10.0.0.1 to 10.0.0.22.
**Cause:** The peers were configured before the zebra route-map that makes the loopback the source address. The first handshake left r-cloud from its link address 10.0.0.22. WireGuard *roams*: it adopted 10.0.0.22 as r-cloud's endpoint, and then sent from its own link address. The loopback-only firewall rule dropped all of that.
**Fix:** `turn_on` now sets the route-map and loads the firewall table first, then creates the tunnel. `status` also checks that every peer endpoint is a loopback; `off` removes any trace of a tunnel.
**Verification:** `wg show wg0 endpoints` on every router lists only 10.255.0.x:51820; test 7 of `tests/phase6.sh`.

## [2026-12-21] Traceroute through the tunnel: r-cloud answered from a link address

**Symptoms:** With WireGuard on, hop 2 was 10.0.0.22 (r-cloud's link to r-isp1), and that ICMP answer travelled back to the sensor outside the tunnel.
**Cause:** Linux picks the source of ICMP errors from the route back to the sender; that route (main table) points to the ISP links.
**Fix:** While wireguard is on, `net.ipv4.icmp_errors_use_inbound_ifaddr = 1` on the four routers: the answer comes from wg0's address 10.254.0.1, which the policy rule routes into the tunnel.
**Verification:** `traceroute -I` from a sensor: `10.1.30.1 10.254.0.1 10.100.0.10` (demo 12, test 7).

## [2026-12-21] Plan correction: static routes alone would not keep sensor traffic in the tunnel

**Symptoms:** The plan asks for static routes through the tunnel interfaces "so they win over the OSPF routes". A static route wins only against a route for the *same* prefix: a more specific OSPF route, such as the rogue router's 10.100.0.10/32 in demo 05, would still pull the traffic out of the tunnel.
**Fix:** Policy routing: rules (priority 100) send exactly the site-VLAN ↔ 10.100.0.0/24 traffic to table 200 with static routes through wg0. Rules are checked before the normal table, so no OSPF route can win. On r-cloud, traffic coming out of the tunnels may only go to eth3. Nothing is announced into OSPF.
**Verification:** demo 05 with WireGuard on: the rogue's route is accepted, but no Home sensor traffic arrives at the rogue and ThingsBoard keeps getting data.

## [2026-12-21] Status checks failed now and then: `grep -q` and pipefail (FIXED)

**Symptoms:** In the first full Phase 6 test run, `security/all.sh status` sometimes reported `wireguard: partial` although every router was fine (reproduced: 2 of 8 runs). `apply-state.sh` then "switched on" a router that was on, which rebuilt its tunnel: 4 Factory/Farm sensors had no fresh data for about 36 s (demo 02), and test 5 found "not all measures on".
**Cause:** `docker exec r vtysh -c 'show running-config' | grep -q WG-SRC` under `set -o pipefail`: `grep -q` exits at the first match; if `docker exec` still writes, it gets SIGPIPE and the pipeline counts as failed. It depends on timing, so it is rare. Run on its own it never failed, and a debug copy that stored the output in a variable never failed either.
**Fix:** `grep -c ... >/dev/null` reads all input. Same pattern fixed in `ospf-auth.sh` and `ospf-passive.sh` (Phase 5 code, same risk). A comment in `security/lib.sh` warns about it.
**Verification:** 20 runs of `security/all.sh status` in a row: all on.

## [2026-12-21] Phase 5 tests switched the Phase 6 measures back on (FIXED)

**Symptoms:** `tests/run_all.sh` switches the Phase 6 measures off for `tests/phase5.sh`, but from the first demo on they were on again: each demo ends with `security/apply-state.sh`, and `state.conf` now says `on`.
**Fix:** `security/lib.sh` reads the wanted state from `$IOT_STATE_CONF` if set. `tests/phase5.sh` points it to a copy of `state.conf` with the Phase 6 lines `off` while it runs (only if they were off at its start).
**Verification:** second full run: Phase 5 runs with plain MQTT throughout.

## [2026-12-21] Demo 01 found no spoofed packets with WireGuard on (FIXED)

**Symptoms:** "BEFORE: 0 of 3 spoofed packets seen" when the demo ran with the Phase 6 measures on.
**Cause:** The faked source 10.1.20.99 is in a Home VLAN, so the policy rule sends the packets into the tunnel: on r-home eth1 they are encrypted.
**Fix:** The demo watches wg0 when the tunnel is up, eth1 otherwise.
**Verification:** demo 01 with all 12 measures on: 8 passed.

## [2026-12-21] F3: live data back after 12-16 s with TLS/WireGuard (limit was 15 s)

**Symptoms:** F3a/F3b with the Phase 6 measures on: the last Home sensor delivered live data 16.4 s after L1 came back (plain MQTT: 8-10 s). No reading lost, F3a without reconnects.
**Cause:** TCP backoff. During an outage TCP doubles the wait before each new retransmission, starting at the RTO. Measured RTO (`ss -ti` in the sensors): plain 201 ms (round trip 0.3-0.5 ms); with TLS + WireGuard 201-234 ms (round trip 0.7-16 ms, more variance). After 15 s down the next retry can be up to 2^6 x RTO = 13-15 s away, plus 2-3 s until OSPF routes again. Checked and ruled out: ICMP "unreachable" messages (r-home sends none in either mode).
**Fix:** The limit in `tests/phase4.sh` is 20 s when the sensors use TLS or WireGuard is on, 15 s for plain MQTT (the Phase 4 value, unchanged). The 15 s was a test value chosen in Phase 4 from plain-MQTT runs, not a requirement.
**Verification:** second full run (Phase 6 test 8).

## [2026-12-21] F3b: one sensor opened 2 TCP connections in one connect attempt

**Symptoms:** Second full run, Phase 6 test 8: "F3b L1 down 90 s: 7 new Home connections, expected 6". home-temperature logged "MQTT connection up" twice, 4 s apart, from the same `mosquitto_pub`. No reading lost, live data back after 16.1 s.
**Cause:** The connect attempt had started while L1 was down. Right when L1 came back, its first TCP connection did not complete the MQTT login, and libmosquitto opened a second connection by itself. The containers were recreated later in the run (test 12), so the exact reason for the first failure is not in the logs; a rerun with a capture on r-cloud did not repeat it (1 of 4 F3b runs with TLS + WireGuard).
**Fix:** The check in `tests/phase4.sh` allows at most 2 new connections per sensor and names extra ones; more would mean a reconnect storm, which is what the check is for.
**Verification:** `ONLY=failover tests/phase6.sh`.

## [2026-12-21] Small test fixes during Phase 6

- `git check-ignore -q` takes only one path (`fatal: --quiet is only valid with a single pathname`): test 2 checks the paths one by one.
- tcpdump without `-v` does not print "frag" for later fragments: test 9 counts `ip-proto-17` lines.
- F4 counted "MQTT connection up" only from the end of the attach script, so a sensor that connected while the script was still checking was missed ("17 of 18 logged"): now counted from the restart command.
- `tests/tb_query.py` needs the variables of `.env` in the environment (the test scripts load them; by hand: `set -a; . ./.env; set +a`).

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
