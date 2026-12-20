# Phase 4 — Sensors sending data, ThingsBoard devices and dashboards, failover with data

**Status:** done · **Date:** 2026-12-20

## 1. Summary

All 18 sensors send a realistic reading every 5 s to ThingsBoard (10.100.0.10:1883) through
the lab routers, each over one persistent MQTT connection inside a restart loop with a
random 2–5 s delay. `scripts/provision_tb.sh` creates everything ThingsBoard needs (16
device profiles, 18 devices with attributes, 3 site assets, token files, 4 dashboards) and
changes nothing when run again.

The failover tests now use the stored sensor data. Where a backup path exists (F1, F2)
nothing is noticeable. When Home is cut off (F3) or ThingsBoard restarts (F4), live data
stops for that time, and the missed readings are filled in afterwards, because each reading
carries its own timestamp and is sent again after a lost connection.

Connections are still plain MQTT without encryption (Phase 6) and nothing is filtered yet
(Phase 5).

## 2. Plain-language explanation

**What happens now.** Every sensor container runs a small program, `sensors/sensor.sh`.
Every 5 seconds it makes up a realistic reading (for example "temperature 22.4") and sends
it to ThingsBoard over the lab network. ThingsBoard stores it and shows it on dashboards.
Before, the sensors only had addresses; now they talk.

**MQTT** is the message protocol most IoT devices use. A device opens one TCP connection to
a server called the **broker** (here ThingsBoard, port 1883) and **publishes** short
messages to a **topic** (`v1/devices/me/telemetry`). Keeping one connection open is much
cheaper than connecting for every reading, and it is what the security plan asks for.

- **QoS 1** ("at least once"): the broker answers every message with a **PUBACK**
  (acknowledgement). Until that arrives, the client keeps the message and sends it again
  if needed, so nothing is lost on the way.
- **Keepalive** (30 s): if the client has nothing to send for 30 s, it sends a tiny
  **PINGREQ**, and the broker answers **PINGRESP**. That shows both sides the connection
  is still alive. If no answer comes, the client gives up on the connection.
- **Access token**: ThingsBoard identifies a device by a secret string sent as the MQTT
  user name. Each sensor has its own token in a file that is git-ignored and readable only
  by the owner (mode 600). The token is put in a private options file, not on the command
  line, because on Linux any user can list all processes with their command lines (`ps`).
- **TLS** (Phase 6) will encrypt the connection. The script is ready: setting the port
  and a CA file (and for X.509 a certificate and key) through environment variables is
  enough.

**The restart loop.** `generator | mosquitto_pub -l` means: the generator prints one JSON
line per reading, and `mosquitto_pub` (the Mosquitto command-line publisher) sends each
line as one message over its one connection. If mosquitto_pub stops, the script waits a
**random 2–5 s** and starts it again. The randomness matters when many devices lose the
connection at once (for example when ThingsBoard restarts): they don't all come back in
the same instant, a "thundering herd" that could overload the server.

**ThingsBoard objects.**
- A **device** is ThingsBoard's record of one sensor: its telemetry, its token, its
  attributes. The 18 devices have exactly the container names.
- A **device profile** holds settings shared by devices of one kind (later also alarm
  rules). There is one per sensor type, 16 in total, because Home and Farm humidity
  sensors share one.
- **Server attributes** are facts about a device that the server keeps (here site, VLAN,
  IP, MAC, sensor type). Dashboards show them in tables. `inactivityTimeout` is a special
  one: if ThingsBoard hears nothing from a device for that long (30 s), it marks it
  **inactive**.
- An **asset** is a thing that sends no data but groups devices: one per site. A
  **relation** ("Home *Contains* home-temperature") links them, so later phases can give a
  customer one site.
- A **dashboard** is a page of **widgets** (value cards, charts, tables). The widgets get
  their data through **entity aliases**: here "the device named home-temperature" or
  "all devices whose name starts with home-". Aliases by name instead of internal IDs make
  the dashboard files work on any ThingsBoard.
- **Telemetry** (time series) are the readings over time. **Latest telemetry** is the newest
  value of each key.

**Realistic values.** Each sensor type has a small generator. Most values do a **random
walk**: each reading is the previous one plus a small random step, pulled gently back
towards a typical value and never leaving its normal range ("mean-reverting"). Events
happen with fixed probabilities: a door opens about every 10 minutes for 10–60 s, lights
switch about 4 times an hour, the farm irrigates 6 minutes in every 30 (moisture rises,
the tank drains faster, water flows). The energy meter only counts up.

**Idempotent provisioning.** `scripts/provision_tb.sh` describes the wanted state (from
`sensors/devices.conf`), compares it with ThingsBoard through the REST API and only
creates or changes what differs. Running it twice changes nothing the second time. That
makes it safe to run after any change, and it rebuilds everything on an empty ThingsBoard.

**Failover with real data.** The earlier phases measured failover with pings. Now the
tests cut links while the sensors send, and look at the stored data: the **largest gap**
between two readings of a device (normally 5 s) and the number of **reconnects**
(new mosquitto_pub processes and new TCP connections, from the sensors' logs).

- If a backup path exists (F1, F2), OSPF reroutes in well under a second. TCP doesn't
  notice: same connection, no gap.
- If a site is cut off (F3, Home has only one uplink), packets can't get through. TCP
  **retransmits** the unacknowledged message with growing pauses, and later readings wait.
  When the link is back, everything goes out at once, in a **burst**.

**Client timestamps and the backlog.** If ThingsBoard stamps readings on arrival, a burst
gets one and the same time, and since it keeps one value per time, most of the burst is
overwritten. So each reading now carries the time it was *measured*
(`{"ts": ..., "values": {...}}`). The sensor also writes each reading to a small **backlog**
file and sends that again after a lost connection. Sending a reading twice does no harm,
because the second copy has the same time and value (such an operation is called
**idempotent**, like the provisioning script). The result: during an outage the chart has a
hole, and afterwards the hole fills in.

## 3. Changes

| File | Status | What |
|---|---|---|
| `.gitignore` | modified | `sensors/tokens/` (committed before any token existed) |
| `sensors/sensor.sh` | added | telemetry loop: one `mosquitto_pub -l` connection, restart loop with random 2–5 s delay, timestamped logs, connection watch, client timestamps, resend backlog, inject/pause hooks, TLS-ready env vars, token via private options file |
| `sensors/lib.awk`, `sensors/types/*.awk` (16) | added | value generators (BusyBox awk) |
| `sensors/devices.conf`, `sensors/ranges.conf` | added | the 18 devices (site, VLAN, IP, MAC, type) and every key's unit and normal range: single source for provisioning, dashboards, tests |
| `sensors/tokens/<device>.token` (18) | created on the server, **git-ignored** | access tokens, mode 600, written by `provision_tb.sh` |
| `scripts/provision_tb.sh` | added | idempotent ThingsBoard provisioning (profiles, devices, attributes, assets, relations, tokens, dashboards) |
| `thingsboard/dashboards/build_dashboards.py`, `widget-defaults/*.json`, `home.json`, `factory.json`, `farm.json`, `overview.json` | added | dashboard generator, ThingsBoard 4.3 widget defaults, the 4 dashboards |
| `configs/sensors/sensor-init.sh` | modified | after eth1 is up, `exec sh /sensors/sensor.sh` |
| `lab/iot.clab.yml` | modified | sensor group: read-only binds of the sensor code, env `INTERVAL`, `MQTT_HOST`, `MQTT_PORT`, `MQTT_KEEPALIVE`; per node `DEVICE_NAME`, `SENSOR_TYPE` and its own token bind |
| `tests/phase4.sh`, `tests/tb_query.py`, `tests/check_dashboards.py` | added | Phase 4 tests, REST helper (gaps, ranges, freshness), dashboard validator |
| `tests/run_all.sh` | modified | runs `phase4.sh` |
| `docs/thingsboard-guide.md` | modified | new section 6 (dashboards + checklist, live data, add/remove a sensor, interval, hooks, rebuild), protected names in section 4, log row 4 |
| `docs/design.md`, `docs/deployment.md`, `docs/problems.md`, `docs/CHANGELOG.md`, `docs/phases/README.md`, `lab/README.md` | modified | sensor telemetry design + units table, Phase 4 deployment section 13, problems, log, status |

ThingsBoard (not files): 16 device profiles, 18 devices with 6 server attributes each, asset
profile `site`, 3 assets, 18 `Contains` relations, 4 dashboards.

## 4. Commands run

On the server, in `~/iot-network-lab`:

```bash
tests/run_all.sh                                        # baseline before Phase 4: all PASS
scripts/provision_tb.sh                                 # run 1 creates everything, run 2: "Done: 0 changes."
python3 thingsboard/dashboards/build_dashboards.py      # writes the 4 dashboard files
scripts/provision_tb.sh                                 # imports them
containerlab deploy -t lab/iot.clab.yml --reconfigure   # sensors start sending
lab/attach-thingsboard.sh                               # after every redeploy
tests/phase4.sh
tests/run_all.sh
```

No sudo was needed and no port was opened or published.

## 5. Test results

Full run of `tests/run_all.sh`: base 4, P0 28, P1 28, P2 64, P3 44, P4 39: all PASS

| # | Test | Result |
|---|---|---|
| 1 | Earlier phases | PASS: base 4, Phase 0 28, Phase 1 28, Phase 2 64, Phase 3 44 |
| 2 | Provisioning twice; dashboards | PASS: 96 items unchanged, 0 changes; every widget type, alias and data key of the 4 dashboards resolves |
| 3 | 18 devices active, every key newer than 15 s | PASS: 18 of 18 active, oldest key 5.5 s old |
| 4 | Values of the last 10 min in range | PASS: 2516 values, 0 out of range |
| 5 | One connection per sensor; capture on r-cloud eth3 | PASS: 18 of 18; MQTT from 6 addresses each in 10.1, 10.2 and 10.3 |
| 6 | Inject hook; sensor timestamps | PASS: value read back exactly once, normal readings continue, file deleted; stored timestamps and values equal the sensor's own |
| 7 | Failover F1–F4, pause | PASS, table below |
| 8 | Tokens | PASS: 18 files, mode 600, git-ignored; no token in tracked files, git history or host `ps` |
| 9 | Resources | below |

### Failover

"Largest gap" is the longest time between two readings **in the stored data**, so it shows
lost readings (normal: 5–6 s). "Live data back" is when the first reading measured after the repair was
visible in ThingsBoard.

| Test | Largest gap Home / Factory / Farm | Reconnects | Live data back | Readings lost |
|---|---|---|---|---|
| F1: L2 down 30 s | 6 / 5 / 5 s | 0 | never interrupted | 0 |
| F2: L6 down 30 s | 6 / 5 / 6 s | 0 | never interrupted | 0 |
| F3a: L1 down 15 s | 5 / 6 / 6 s | 0 (connections survived) | Home: 9.5 s after the repair | 0 |
| F3b: L1 down 90 s | 6 / 6 / 6 s | Home: 6 new connections after 35 attempts; others 0 | Home: 8.9 s after the repair | 0 |
| F4: ThingsBoard restart | 6 s (all 18) | 18 new connections after 138 attempts | at most 17 s after the attach script (58 s after the restart command) | 0 |

What exactly happens:

- **F3a.** The TCP connection survives. Linux keeps retransmitting the first unacknowledged
  reading; the later ones wait behind it. After the repair OSPF needs a few seconds to find
  its neighbour again, then the next retransmission gets through: ThingsBoard answered again
  7.0 s after the repair and acknowledged 5 readings within a second.
- **F3b.** After about 55 s without an answer the client closes the connection and
  `sensor.sh` starts its retry loop. Each attempt fails after about 2 s (sometimes 8 s)
  while Home is cut off. After the repair each sensor connects once and resends its backlog
  (home-temperature: 44 readings). All 18 readings of the 90 s outage are stored for each of
  the 6 sensors.
- **F4.** ThingsBoard answers HTTP again about 40 s after the restart command, then
  `lab/attach-thingsboard.sh` reconnects it to the lab. The sensors opened their new
  connections spread over 4 s (9 s in two earlier runs); the 138 logged delays were between
  2.1 and 5.0 s. ThingsBoard accepts connections a few seconds before it can check tokens,
  so it then logged all 18 sensors in within 1.4 s.

F4 was run again on its own after a test fix: in the full run the polling went device by
device against a ThingsBoard that had just started, and showed 36 s instead of 17 s. The
table has the values of the second run. The full run also lost no reading.

Before client timestamps (same day, previous version) the stored Home data had a gap of
26–28 s in F3a and 100–103 s in F3b.

### Does a silent but connected device go inactive?

**It stays active.** With `/tmp/pause` set for 130 s on home-humidity (inactivity timeout
30 s) no reading was sent (data gap 140 s), but `active` was true in all 25 checks, and at
the end `lastActivityTime` was only 16 s old. mosquitto_pub sends an MQTT keepalive ping
every 30 s, and ThingsBoard counts it as activity. The connection stayed the same.

So **"active" means "connected", not "sending data"**. A sensor that is connected but
silent must be detected another way, for example with an alarm on missing telemetry (Phase 7).
A sensor that is really cut off does go inactive: with its switch port down, 50–60 s later;
4 s after the port came back it was active again (manual check).

### Resources

| | Phase 3 | Phase 4 |
|---|---|---|
| RAM used / available | 1.9 / 1.9 GiB | 1.8 / 2.0 GiB |
| ThingsBoard memory | 924 MiB | 951 MiB |
| PostgreSQL memory | 188 MiB | 127 MiB |
| Each sensor | ~0.55 MiB | ~1.8 MiB (18 sensors: 33 MiB) |
| ThingsBoard CPU | not recorded | 3.7–14.4 %, mean 6.6 % (5 samples, shortly after the failover tests) |

Phase 3 did not record ThingsBoard's CPU, so there is no measured before/after comparison.

## 6. How to check it yourself

On the server (`ssh <VM_USER>@<VM_IP>`, then `cd ~/iot-network-lab`):

```bash
FAILOVER=0 tests/phase4.sh                     # ~1 min: provisioning, freshness, ranges, connections, inject, tokens
tests/phase4.sh                                # ~13 min: plus F1-F4 and the pause test (restarts ThingsBoard once)
scripts/provision_tb.sh | tail -1              # "Done: 0 changes."
docker logs --tail 5 clab-iot-factory-smoke    # start, connect attempts, "MQTT connection up"
docker exec clab-iot-home-lights netstat -tn   # one ESTABLISHED connection to 10.100.0.10:1883
docker run --rm --network container:clab-iot-r-cloud nicolaka/netshoot:v0.17 \
  tcpdump -i eth3 -nn -c 10 tcp port 1883     # MQTT from 10.1-3.x.x arriving at ThingsBoard
. scripts/lib.sh && load_env && python3 tests/tb_query.py fresh 15
```

In the browser: open the four dashboards and go through the checklist in
`docs/thingsboard-guide.md` section 6.1.

See a failover in the data yourself (Factory reroutes, no gap):

```bash
docker exec clab-iot-r-factory ip link set eth1 down; sleep 30; docker exec clab-iot-r-factory ip link set eth1 up
# then: dashboard "IoT lab - Factory", charts continue without a gap
```

## 7. How to undo it

```bash
cd ~/iot-network-lab
# stop the telemetry but keep the lab: go back to the Phase 3 commit of the topology and init script
git checkout 6f2c211 -- lab/iot.clab.yml configs/sensors/sensor-init.sh
containerlab deploy -t lab/iot.clab.yml --reconfigure && lab/attach-thingsboard.sh
```

To remove the ThingsBoard objects: **Dashboards** → tick the four `IoT lab - …` dashboards →
delete; **Entities → Devices** → tick the 18 lab devices → **Delete devices**; **Entities →
Assets** → delete `Home`, `Factory`, `Farm`; **Profiles → Device profiles** / **Asset
profiles** → delete the 16 type profiles and `site` (only possible once no device uses
them). Then `rm -f sensors/tokens/*.token`. Their telemetry is deleted with the devices.
`git revert` of the Phase 4 commits removes the files (keep `.gitignore`'s
`sensors/tokens/` line as long as token files exist).

## 8. Problems and open issues

Details of each problem: `docs/problems.md`.

**Corrections to the Phase 4 plan**

| Plan said | What really happens | What was done |
|---|---|---|
| In F3b the broker drops the sessions and mosquitto_pub exits | ThingsBoard keeps a session for up to 600 s. The client closes the silent connection after about 55 s, and mosquitto_pub then reconnects **by itself** without exiting. In F4 all 18 came back in the same second, without the random delay | `sensor.sh` stops mosquitto_pub when its connection is gone, so every reconnect uses the random 2–5 s delay |
| After F3a a burst of delayed QoS 1 messages arrives | It does, and ThingsBoard acknowledges it, but with arrival timestamps most of the burst was overwritten | Client timestamps and a resend backlog (your decision) |
| Gap = length of the outage | True for **live** data only; the stored data is now complete | The tests measure both: lost data (gap) and time until live data is back |
| `mosquitto_pub -u <token>` | Any user of the VM could read the token with `ps` | The token is in a private options file (mode 600) |
| `/tmp/pause` for 60 s | ThingsBoard checks for inactive devices only every 60 s, so 60 s proves little | The test pauses for 130 s |

**Open issues**

- MQTT is unencrypted: anyone who can capture on an ISP link can read the tokens (Phase 6).
- Readings that were still in the backlog when the **lab is redeployed** are lost, and in an outage longer
  than 1 hour the oldest are lost.
- Resent readings pass the rule chain a second time. Alarm rules in Phase 7 must tolerate that.
- A sensor's timestamp is trusted as it is: a device with a valid token could send false times.
- How the dashboards look has not been checked by a person yet (checklist: guide section 6.1).
