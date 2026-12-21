# Phase 7 — Security, ThingsBoard application layer

Date: 2026-12-21. Status: done. Design: `../design.md`, section "Application layer". Hands-on
manual: `../thingsboard-guide.md`, section 7.

## 1. Summary

Five new security measures in the toggle framework (`security/<measure>.sh on|off|status`,
wanted state in `security/state.conf`, default **on**), group `application`:

| Measure | What "on" means |
|---|---|
| **port-isolation** | On every lab switch the sensor ports are isolated from each other: a sensor reaches only its router, not the sensor next to it. |
| **tb-customers** | Each site is a ThingsBoard customer (`Home`, `Factory`, `Farm`) that owns its 6 devices, its site asset and its dashboard, with its own user. The overview stays with the tenant. |
| **tb-rate-limits** | ThingsBoard accepts at most 20 telemetry messages per second and 600 per minute from one device, 300/s and 12000/min from all together. |
| **tb-alarms** | 41 alarm rules: "Device offline" after 30 s of silence, 9 threshold alarms (gas leak, smoke, motor overheating, …), "Invalid data" for impossible values. Alarm tables on all dashboards. |
| **login-lockout** | New passwords need 12 characters; an account locks after 5 wrong passwords in a row (at the 6th). |

Two actions for an incident (scripts, not toggles): `security/revoke.sh <device>` takes the
device's credentials away in ThingsBoard, and `security/quarantine.sh <device> on` cuts the
device off at its routers.

Supporting pieces:
- Step 0: the unused ThingsBoard demo data removed (list approved by the project owner,
  database backup first; `scripts/tb_cleanup_demo.sh`).
- Sensors resend their backlog after an outage at most 5 readings per second, newest first,
  so it fits under the rate limits.
- Demos 13 and 15–20, `tests/phase7.sh`; Phases 5 and 6 are tested with the Phase 7 measures off.
- The ThingsBoard guide got a full section on all of it (accounts, alarms, limits, lockout,
  revoking, audit logs, what the scripts depend on).

**Detect and respond, the hacked smart light (demo 13 + 16 + 17):** the light floods
ThingsBoard → the rate limit closes its session after the 21st message (demo 17); cut off, it
raises "Device offline" (demo 16); the administrator revokes its credentials → ThingsBoard
ends its open session in the same second; quarantine → the light cannot even reach its gateway;
the other 17 sensors never notice; after the repair, quarantine off and restore → the light is
back 6 s later (demo 13).

Test results in section 5.

## 2. Plain-language explanation

**Multi-tenancy.** One ThingsBoard installation can serve several separate organisations
(*tenants*), each with its own devices, dashboards and users, who never see each other's
data. This project uses one tenant: the project itself.

**Tenant vs. customer.** Inside a tenant, a *customer* is a group the tenant shares things
with, for example a client or, here, a site. The tenant administrator creates the customer,
assigns devices, assets and dashboards to it and creates its users. A customer user sees
only what is assigned to their customer and can change very little: no device settings, no
credentials, no rules. So the farm manager sees the farm and nothing else; if their password
is stolen, the attacker sees one site, not all three. Before Phase 7 there was one powerful
account that saw and controlled everything.

**Rate limiting at the application layer.** Phase 5 already limits *packets* and
*connections* per sensor address on r-cloud. That cannot see what is inside the encrypted
connection, and a device can pack many messages into few packets. ThingsBoard knows which
*device* sent each *message*, so it can count messages per device: "home-lights may send at
most 20 per second". A hacked device that floods with its own valid credentials is stopped
there. Over the limit ThingsBoard closes the device's connection (measured).

**Alarm rules.** A rule says "if this value goes above that number, raise an alarm with this
name and severity; when it is back to normal, clear it". ThingsBoard keeps a list of alarms,
shows them on dashboards and lets a person acknowledge ("I've seen it") or clear ("it's over")
them. Three kinds here: *inactivity* (a device went silent: broken, unplugged or cut off),
*anomaly* (a real-world problem: gas, smoke, overheating) and *data integrity* (a value that
cannot be true, such as humidity 150 %: a broken or tampered device).

**Rule chains.** Every message in ThingsBoard passes through a *rule chain*: a flow of
processing steps (save the telemetry, save attributes, create alarms, forward somewhere).
The project does not change the rule chain. In ThingsBoard 4.3 alarm rules are separate
"calculated fields" on the device profile and work without touching the chain, so a mistake
cannot silently stop telemetry from being saved.

**Credential revocation.** A device logs in with a credential: a token or a certificate.
Revoking it means the server no longer accepts it. ThingsBoard has no revocation list, so
`revoke.sh` replaces the device's credential with a random token that nobody knows. Measured:
ThingsBoard also ends the session that is already open, in the same second, so the device is
out at once, not only at its next login.

**Quarantine.** Revoking stops the device from talking to ThingsBoard, but it is still on the
network and could scan or attack other things. Quarantine tells the routers to drop every
packet from and to the device's address, like unplugging its cable remotely, and deletes the
connections the routers remember for it. It is lifted when the device is repaired.

**Account lockout.** Without a limit, anybody who can reach the login page can try passwords
forever (guessing). With lockout, the account is disabled after a few wrong tries in a row and
an administrator must enable it again. The price: an attacker can lock an account on purpose.
A minimum password length (12) makes guessing hopeless anyway.

**Port isolation.** Normally a switch lets every port talk to every other port in the same
VLAN; two sensors in the same VLAN reach each other directly, and one can pretend to be the
router (ARP spoofing) to read the other's traffic. With *isolated* ports, a port may only talk
to non-isolated ports, here the trunk to the router. The sensors still reach the router and
ThingsBoard, but not each other.

## 3. Changes

| File | Change |
|---|---|
| `scripts/tb_cleanup_demo.sh` (new) | removes the approved list of unused demo data, by exact name, idempotent |
| `security/port-isolation.sh` (new) | `bridge link set dev <port> isolated on/off` for every access port (trunk from `configs/switches/<sw>.conf`) |
| `security/tb-customers.sh` (new) | customers, users (activation through the API, password from `.env`), assignment of devices, asset and dashboard |
| `security/tb-rate-limits.sh` (new) | tenant profile `Default`: device `20:1,600:60`, tenant `300:1,12000:60` (sysadmin) |
| `security/tb-alarms.sh`, `scripts/tb_alarm_rules.py`, `configs/thingsboard/alarm-rules.json` (new) | 41 alarm rules as calculated fields, fingerprinted, only changed rules replaced |
| `security/login-lockout.sh` (new) | security settings: minimum length 12, max failed logins 5; `unlock EMAIL` |
| `scripts/tb_test_user.sh` (new) | customer `Test accounts`, user `lockout-test@lab.local` (demo 19 only) |
| `security/revoke.sh`, `security/quarantine.sh` (new) | the two incident actions |
| `security/x509.sh` | skips devices in `secrets/revoked.list` |
| `security/lib.sh`, `all.sh`, `state.conf` | group `application` (`APP_MEASURES`); helpers for sysadmin and customer logins, `state_with_off`, `env_new_password`, sites; five new lines, on |
| `scripts/lib.sh`, `scripts/change_tb_passwords.sh`, `tests/phase0.sh` | passwords no longer on a command line (jq via environment, curl via stdin) |
| `scripts/provision_tb.sh` | dashboard updates keep their customer assignment |
| `sensors/sensor.sh` | backlog resent newest first, at most 5 per second, next to live readings |
| `thingsboard/dashboards/build_dashboards.py`, `*.json`, `widget-defaults/alarms_table.json` | alarm table on each site dashboard and the overview |
| `.env.example`, `.gitignore` | placeholders for the four new passwords; `__pycache__/` |
| `demos/lib7.sh`, `demos/13`, `15`–`20` (new) | before/after demos |
| `tests/phase7.sh` (new), `tests/phase5.sh`, `tests/phase6.sh`, `tests/run_all.sh` | Phase 7 tests; earlier phases run with the later measures off |
| docs | this file, `README.md`, `../design.md`, `../deployment.md` (section 16), `../thingsboard-guide.md` (sections 1, 3.6, 4, 6.7, 7, 8), `../problems.md`, `../CHANGELOG.md` |

## 4. Commands run

On the server, from `~/iot-network-lab` (passwords are never printed):

```bash
tests/run_all.sh                         # before starting: all PASS (base, phases 0-6)
docker compose -f thingsboard/docker-compose.yml exec -T postgres pg_dump -U postgres -Fc thingsboard \
  > backups/tb-20261221-0226-before-demo-cleanup.dump
scripts/tb_cleanup_demo.sh               # step 0 (approved list)
security/port-isolation.sh on; security/tb-customers.sh on; security/tb-rate-limits.sh on
security/tb-alarms.sh on; security/login-lockout.sh on      # each also off / on again / status
scripts/provision_tb.sh                  # dashboards with alarm tables
containerlab deploy -t lab/iot.clab.yml --reconfigure && lab/attach-thingsboard.sh && security/apply-state.sh
demos/run_all.sh --quiet 13 15 16 17 18 19 20
tests/run_all.sh
```

## 5. Test results

`tests/run_all.sh` (2026-12-21, everything from scratch): base and Phases 0–3, 5, 6 **PASS**
(Phase 5: 57/57 with Phases 6–7 off; Phase 6: 82/82 with Phase 7 off). Phase 4: 38/39, and
Phase 7: 74/80. All failures were in test code, not in the measures. They are fixed and the
affected parts were rerun (`ONLY=provisioning tests/phase4.sh`, `ONLY="demos7 demos_old"
tests/phase7.sh`): **Phase 4 provisioning 2/2, all 20 demos PASS** (demo 10 after one more
fix, below). The failures:
- Phase 4 test 2: `tests/check_dashboards.py` did not know the device-type filter of the new
  overview alarm table, and crashed.
- Demos 13, 15, 16, 17 run from `demos/run_all.sh` (working folder `demos/`) could not find
  `lib7.sh` (the standalone runs had used `bash demos/…`).
- Demo 03: its "before" step expects the stranger to reach the power meter; port isolation
  now prevents that (Phase 7 working). The demo switches port isolation off for that step.
- Demo 05: one run found no Home reading in a 12 s window; it passed in every run since.
- Demo 13 (seen in the rerun): "session still open" after the quarantine was the light's own
  kernel still listing a dead connection; the check now looks at ThingsBoard's side.
- Demo 10 (seen in the rerun, a Phase 5 demo): 154 log lines for a flood that took 13 s instead
  of 10 s on the busy server; the bound was fixed at 150. It now follows the measured duration
  (20 + 10 per second): 123 lines, at most 155 allowed.

| # | Test | Result |
|---|---|---|
| 1 | Earlier phases (0–6) | PASS (Phase 4 after the checker fix) |
| 2 | Idempotency: each of the five toggles on twice and off twice ("no change" the second time), all off then all on, `provision_tb.sh` (0 changes) and `tb_test_user.sh` again | PASS (6/6) |
| 3 | All 17 measures on: 18/18 active, every key fresh; after 10 min still fresh, largest gap 6.0 s, **no alarm raised in 10 min** with all 41 rules active | PASS |
| 4 | Failover with everything on: F1/F2 gap 6.0 s, 0 reconnects; F3a 0 reconnects; **F3b**: the 90 s backlog (18 readings per Home sensor) got through the rate limits, nothing lost, live data back 17.1 s, 1 new connection per sensor, 0 rate-limit log lines; "Device offline" for **exactly the 6 Home devices**, all cleared once Home was back, no other alarm; **F4**: live data back 7.0 s after the attach, nothing lost; 18 "Device offline" alarms during the restart, all cleared | PASS (12/12 + 5/5 + 6) |
| 5 | Customer isolation matrix through REST: each of the 3 users can read its 6 devices and their telemetry and gets 403 for the other 12 (36/36 each); device list = its 6, dashboard list = its site dashboard only; credential change 403; tenant device list 403; overview assigned to no customer | PASS (16/16) |
| 6 | Phase 7 demos 13, 15–20 | PASS after the fixes (see above) |
| 7 | Earlier demos 01–12 and 14 with Phases 5–7 on | PASS after the fixes (11/13 in the full run, 13/13 in the rerun after the demo 10 fix) |
| 8 | Redeploy + attach + apply-state: 11 measures applied (the ThingsBoard ones survive in the database), 17/17 as in `state.conf`, sensors back, port isolation on the new switches, no active alarm 40 s later | PASS (7/7) |
| 9 | Resources (below) | recorded |

### Demos (before → after)

| Demo | Before (measure off) | After (measure on) |
|---|---|---|
| 13 revoke + quarantine | the light connected, its credentials accepted | revoke: **ThingsBoard ends the open session in the same second**, new logins refused, no data; quarantine: the light cannot reach its gateway or ThingsBoard, drops counted; the other 17 without gap (6.0 s); after quarantine off + restore: data again 6 s later |
| 15 customers | one tenant account sees all 18; `home-user` sees nothing | `home-user` sees exactly the 6 Home devices and only the Home dashboard; Factory device and telemetry 403, overview 403, credential change 403 |
| 16 alarms | gas 80 ppm and humidity 150 % stored without any alarm | "Gas leak" (Critical) raised and cleared by the next normal reading; "Invalid data" for humidity 150, cleared; switch port cut → "Device offline" after 43 s, cleared 3 s after the port came back |
| 17 message flood (100/s for 20 s) | 2000 of 2000 stored, other sensors no gap | 20–21 stored, **ThingsBoard closes the flooding session at once** (mosquitto_pub exit 141 = connection closed), other sensors no gap; the light reconnects 6–7 s after it is released |
| 18 default passwords | (always on since Phase 0) | `sysadmin/sysadmin`, `tenant/tenant`, `customer/customer`: 401; the `.env` passwords work |
| 19 login lockout | 6 wrong passwords, the right one still works; a 7-character password accepted | 6th wrong password locks ("User account is not active", even for the right password); unlock → works; a 7-character password rejected (400) |
| 20 port isolation | home-temperature pings home-humidity; ARP spoof makes home-humidity send its traffic to home-temperature | ping fails; the spoof has no effect (gateway MAC unchanged); both still reach their gateway and ThingsBoard |

### Rate limits and the backlog

| | Value |
|---|---|
| Device limit | 20 messages/s and 600/min (`20:1,600:60`) |
| Tenant limit | 300/s and 12000/min (`300:1,12000:60`) |
| Normal sensor | 0.2 messages/s, 12/min |
| Backlog resend | ≤ 5/s per sensor, newest first, plus live readings: ≤ 6/s, ≤ 312/min; 1 h backlog (720) in 144 s; 18 sensors together about 100/s |
| Over the limit | ThingsBoard closes the device's MQTT session at the first message over the limit; nothing after it is stored |
| F3b (90 s outage) | backlog through, 0 readings lost, 0 rate-limit events |

### Alarms during failover

| Event | Alarms |
|---|---|
| F1, F2 (ISP link down 30 s) | none |
| F3a (Home cut off 15 s) | none (shorter than the 30 s inactivity timeout) |
| F3b (Home cut off 90 s) | "Device offline" for the 6 Home devices, all cleared after the restore |
| F4 (ThingsBoard restart) | "Device offline" for all 18 (ThingsBoard was down about 45 s), all cleared |

### Resources

| | Phase 6 (12 measures) | Phase 7 (17 measures) |
|---|---|---|
| RAM used / available | 2.0 GiB / 1.8 GiB | 2.0 GiB / 1.8 GiB |
| ThingsBoard | 1019 MiB | 917 MiB (after its restart in F4) |
| PostgreSQL | not recorded | 228 MiB |
| 18 sensors together | not recorded | 44.5 MiB |
| ThingsBoard CPU, normal load | 2 % | mean 3 %, peak 16 % |

The 41 alarm rules and the customers cost no measurable memory; the ThingsBoard figure moves
by ±100 MiB with Java's garbage collection. No swap.

## 6. How to check it yourself

```bash
security/all.sh status application     # five times "on"
docker exec clab-iot-sw-home bridge -d link show | grep -E "eth[0-9]+|isolated"
docker exec clab-iot-home-temperature ping -c 2 -W 1 10.1.10.12    # fails: same VLAN, isolated
security/quarantine.sh list            # nothing quarantined
security/revoke.sh home-lights status  # not revoked
demos/run_all.sh --quiet 13 15 16 17 18 19 20
ONLY="idempotent matrix" tests/phase7.sh                            # about 2 min
```

In the browser: log in as `home-user@lab.local` (password: `grep TB_HOME_USER_PASSWORD .env`
on the server) in a private window: only the Home dashboard and the 6 Home devices. As tenant:
**Alarms → Alarm list**, and the alarm table at the bottom of each dashboard. Make an alarm:
`docker exec clab-iot-factory-gas-leak sh -c 'echo "{\"gas\": 80}" > /tmp/i && mv /tmp/i /tmp/inject.json'`
→ "Gas leak" (Critical) for 5 s, then cleared by the next normal reading.

## 7. How to undo it

- Switch off, keep everything: `security/<measure>.sh off` for the five measures and set their
  lines in `security/state.conf` to `off`. Customers and users stay (they see nothing); the
  alarm rules are deleted (old alarms stay in the history); rate limits and lockout go back to
  ThingsBoard's defaults; the switch ports are no longer isolated.
- Remove completely: the above, then delete the customers `Home`, `Factory`, `Farm`, `Test
  accounts` in the UI (this deletes their users), remove the `TB_*_USER_PASSWORD` and
  `TB_LOCKOUT_TEST_PASSWORD` lines from `.env`, `git revert` the Phase 7 commits, rerun
  `scripts/provision_tb.sh` (dashboards without alarm tables) and redeploy (old `sensor.sh`).
- The demo data deleted in step 0 can only come back from the backup
  `backups/tb-20261221-0226-before-demo-cleanup.dump` (guide 3.8), which would also undo
  everything after it.

## 8. Problems and open issues

Details in `../problems.md`.

**Corrections to the plan (verified, then changed):**
- **"Lockout after 5 failed logins":** ThingsBoard locks when the count goes *above* the
  setting. With the setting 5 (as the UI label reads), 5 wrong passwords are allowed and the
  6th locks. Kept at 5; demo, script and guide say so.
- **"Flood over its own certificate connection":** ThingsBoard allows one MQTT session per
  device, so a second session with the light's certificate kicks the real light off (and back).
  The demo freezes the light's own MQTT client for the flood, so the flood is the light's only
  session, as with real malware on the light. A finding on its own: a stolen credential cannot
  be used next to the real device unnoticed.
- **"Energy counter going backwards"** is not an alarm rule: a simple rule cannot compare with
  the previous reading. "Invalid data" catches negative energy and all other impossible values.
- **"Inactivity alarm (30 s), rule chain or profile rules":** neither the rule chain nor the
  old profile rules: 4.3's new alarm rules on the server attribute `active` (why: section 2,
  "Rule chains", and the guide 3.6). Measured 43 s from the cut to the alarm (30 s timeout plus
  ThingsBoard's check interval).
- **Backlog after an outage:** the plan left the approach open. Chosen: pacing in `sensor.sh`
  (≤ 5/s, newest first) instead of limits high enough for a burst; see `../design.md`.

**Found and fixed:**
- `provision_tb.sh` would have unassigned a dashboard from its customer on its next update;
  it now keeps the assignment.
- `apply-state.sh` (x509 on) would have undone a revoke; revoked devices are now listed in
  `secrets/revoked.list` and skipped.
- The rate-limit and lockout scripts expected a sysadmin user name in `.env`; they now fall back
  to the default address.
- Passwords were briefly visible in the process list (`jq --arg`, `curl -d`); now passed through
  the environment and stdin, also in the older scripts.
- Demo 17 hung because the flood container ignored the stop signal (`docker run --init` now).

**Open:**
- A customer user can read its own devices' credentials (public certificates with x509 on;
  tokens with x509 off). ThingsBoard CE has no setting for it.
- The lockout lets anybody lock an account on purpose (6 wrong guesses), including sysadmin and
  tenant; unlocking is manual (guide 7.4). The scripts always use the right password.
- The system administrator's change of the security settings does not appear in an audit log
  (the tenant profile change does).
- Sensors can still ping router addresses (Phase 5 limit). A quarantine ends with a redeploy.
- The dashboard eye-check (Phase 4 checklist, now with the alarm tables) is still yours to do.
