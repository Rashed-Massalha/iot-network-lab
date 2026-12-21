# ThingsBoard guide (managing it by hand)

A user manual for the ThingsBoard CE 4.3.1.9 instance of this project. Menu names and
paths below were checked against the UI bundle of the running 4.3.1.9 container
(menu definitions and English labels), not copied from older docs. Step-by-step
click paths were not clicked through by a script; if a button is named slightly
differently on screen, the menu location is still right.

---

## 1. Getting in

| What | Value |
|---|---|
| URL | `http://<VM_IP>:8080` — `<VM_IP>` is the VM's Tailscale address. Tailscale must be connected on your PC. |
| REST API | same host, under `/api/...` (Swagger UI: `http://<VM_IP>:8080/swagger-ui.html`) |
| MQTT | `127.0.0.1:1883` on the VM only (not reachable from your PC on purpose) |
| Inside the lab (Phase 2) | `10.100.0.10` behind r-cloud: MQTT `10.100.0.10:1883` for the lab. The 18 sensor containers send their telemetry there (Phase 4). See sections 5 and 6. |
| Container | `thingsboard` (Compose service `thingsboard-ce`); database container `thingsboard-postgres-1` |

### Accounts and roles

ThingsBoard has three levels of user. Each level only sees what belongs to it.

| Account | Role | Use it for |
|---|---|---|
| `sysadmin@thingsboard.org` | **System administrator.** Manages the whole platform: tenants, tenant profiles (limits), mail server, system-wide security settings. Sees no devices. | Changing platform-wide settings (password policy, rate limits in tenant profiles, queues). Rarely needed. |
| `tenant@thingsboard.org` | **Tenant administrator.** Owns everything in one "organisation": devices, profiles, dashboards, rule chains, customers. | **Almost all project work.** The scripts log in as this account. |
| `customer@thingsboard.org` | **Customer user.** Belongs to a customer of the tenant; sees only the devices and dashboards assigned to that customer. | Checking what a site user would see (Phase 7: one customer per site). |

### Where the passwords are

The demo passwords (`sysadmin` / `tenant` / `customer`) were replaced in Phase 0 with
random ones. They are stored only in `.env` on the server (git-ignored, mode 600):

```bash
ssh <VM_USER>@<VM_IP> "grep '^TB_.*_PASSWORD=' ~/iot-network-lab/.env"
```

| `.env` key | Account |
|---|---|
| `TB_SYSADMIN_PASSWORD` | sysadmin@thingsboard.org |
| `TB_TENANT_PASSWORD` | tenant@thingsboard.org |
| `TB_CUSTOMER_PASSWORD` | customer@thingsboard.org |

If you change a password in the UI, put the new one in `.env` too, or the scripts and
tests can no longer log in.

---

## 2. Navigation map (tenant administrator)

The left-hand menu, top to bottom, as the tenant sees it. "→" means "open the group,
then click". The path is what appears after `http://<VM_IP>:8080` in the address bar.

| Menu | Path | What it is for |
|---|---|---|
| Home | `/home` | Overview page with shortcuts and usage counters. |
| Alarms → Alarm list | `/alarms/alarms` | All active and cleared alarms; acknowledge or clear them here. |
| Alarms → Alarm rules | `/alarms/alarm-rules` | 4.3's alarm rule editor. Tabs **Actual** (new-style rules) and **Old** (rules stored in device profiles). |
| Dashboards | `/dashboards` | Create, open and share dashboards (pages of widgets: charts, gauges, tables, maps). |
| IoT Hub | `/iot-hub` | Catalogue of ready-made solution templates. Not used by this project. |
| Entities → Devices | `/entities/devices` | Every device (sensor). Access tokens, latest telemetry, attributes, alarms, events. |
| Entities → Assets | `/entities/assets` | Non-sending "things" used to group devices (for example a site or a building). |
| Entities → Entity views | `/entities/entityViews` | Restricted views of a device, to share only some of its data. |
| Entities → Gateways | `/entities/gateways` | IoT gateways that connect many non-IP devices. Not used. |
| Profiles → Device profiles | `/profiles/deviceProfiles` | Shared settings for a group of devices: transport (MQTT topics), credentials type, alarm rules (old style), default rule chain. |
| Profiles → Asset profiles | `/profiles/assetProfiles` | Same idea for assets. |
| Customers | `/customers` | Customers of the tenant (for this project: one per site, Phase 7). From here you manage each customer's users, devices and dashboards. |
| Calculated fields | `/calculatedFields` | Values computed from telemetry (for example averages); also the basis of the new alarm rules. |
| Rule chains | `/ruleChains` | The processing pipeline every message goes through (save telemetry, create alarms, forward). Edit with care. |
| Edge management | `/edgeManagement` | ThingsBoard Edge instances. Not used. |
| Advanced features → OTA updates / Version control | `/features/otaUpdates`, `/features/vc` | Firmware updates; Git-based backup of entities. Not used. |
| Resources | `/resources/...` | Widgets library, Image gallery, SCADA symbols, JavaScript library, Resources library. |
| Notification center | `/notification` | Inbox, sent notifications, recipients, templates, notification rules. |
| Mobile center | `/mobile-center` | Mobile app settings. Not used. |
| API usage | `/usage` | How many messages, data points and rule-engine executions the tenant used. Useful during flood demos. |
| Settings | `/settings/...` | Home page, notification, repository (Git), auto-commit, Trendz, AI models. |
| Security → Audit logs | `/security-settings/auditLogs` | Who changed what and when (logins, device changes). |
| Security → OAuth 2.0 | `/security-settings/oauth2` | Single sign-on. Not used. |

**Users:** there is no separate "Users" item for a tenant. Customer users are managed
from **Customers** (see 3.5); tenant administrators are managed by the sysadmin under
Tenants. **Your own account** (profile, password) is under the avatar / account icon
at the top right → **Account** (`/account`), with **Profile** and **Security** tabs.

The **sysadmin** menu is different: Tenants, Tenant profiles, Widgets library, Resources
library, Notification center, and **Settings** (General, Mail server, Notifications,
Queues) and **Security** (General incl. password policy, 2FA, OAuth 2.0, Domains, Clients).

The **customer user** menu is short: Home, Alarms, Dashboards, Entities (Devices, Assets,
Entity views), Edge instances, Notification center → Inbox.

---

## 3. Common tasks

### 3.1 Add a device and copy its access token
1. Log in as **tenant**. **Entities → Devices**.
2. Click **+** (top right) → **Add new device**. Enter a **Name** (for example `test-sensor-02`),
   leave the profile as `default`, click **Add**.
3. Click the device row. In the details panel use **Copy access token**
   (or **Manage credentials** to see or change it).
4. Store the token in `.env` on the server, never in a committed file.

From the command line, `scripts/create_test_device.sh` does the same for `test-sensor-01`.

### 3.2 View a device's latest telemetry
**Entities → Devices** → click the device → tab **Latest telemetry**. Each key
(for example `temperature`) shows its last value and timestamp. The **Attributes**,
**Alarms** and **Events** tabs are next to it (Events shows connection errors).

### 3.3 Create a dashboard and add a widget
1. **Dashboards** → **+** → **Create new dashboard** → title → **Add**. Click it to open.
2. Click the pencil (**edit mode**) at the bottom right → **Add new widget**.
3. Pick a bundle (for example *Charts* → *Time series chart*, or *Cards* → *Value card*).
4. Under **Datasource** choose type **Device**, select the device, add the key (`temperature`).
5. **Add**, resize the widget, then **Save** (the check mark) at the top.

### 3.4 Assign a device to a customer
**Entities → Devices** → tick the device(s) → **Assign to customer** (person-with-arrow
icon) → choose the customer → **Assign**. The customer's users now see that device.
Unassign the same way (**Unassign from customer**).

### 3.5 Create a customer user
**Customers** → on the customer's row click **Manage customer users** (people icon) →
**+** → enter email and name → choose how to activate: **Display activation link** (copy
the link and open it to set a password; no mail server is configured here) → **Add**.

### 3.6 Set an alarm rule in a device profile
1. **Profiles → Device profiles** → click the profile (for example `default`) →
   click the pencil (edit).
2. Tab **Alarm rules** → **Add alarm rule**. Enter an **Alarm type** (for example `High temperature`).
3. Under **Create alarm rules** → **Add create condition** → pick a severity
   (for example *Critical*) → edit the condition: key type **Time series**, key `temperature`,
   operation **greater than**, value `40`.
4. Optionally **Add clear condition** (for example `temperature` less than `35`).
5. Save (check mark). Test by sending a reading above 40; it appears under **Alarms → Alarm list**.

In 4.3 these profile rules are listed under **Alarms → Alarm rules → Old**. The **Actual**
tab holds the new rule type (built on Calculated fields). Phase 7 decides which one the
project uses and updates this section.

### 3.7 Change a password
- Your own: avatar (top right) → **Account** → **Security** → **Change Password**.
  Then update the matching `TB_*_PASSWORD` in `.env`.
- `scripts/change_tb_passwords.sh` only replaces the *default* demo passwords; it does
  not rotate passwords that were already changed. To rotate one, change it in the UI,
  then edit `.env`.

### 3.8 Back up and restore the database

Backups contain everything (devices, tokens, telemetry), so keep them out of git
(`backups/` is git-ignored) and off shared drives.

```bash
cd ~/iot-network-lab && mkdir -p backups
# Back up (custom format, compressed)
docker compose -f thingsboard/docker-compose.yml exec -T postgres \
  pg_dump -U postgres -Fc thingsboard > backups/tb-$(date +%Y%m%d-%H%M).dump

# Restore (replaces the current data!)
docker compose -f thingsboard/docker-compose.yml stop thingsboard-ce
docker compose -f thingsboard/docker-compose.yml exec -T postgres \
  pg_restore -U postgres -d thingsboard --clean --if-exists --no-owner < backups/<FILE>.dump
docker compose -f thingsboard/docker-compose.yml start thingsboard-ce
```

To check a backup without touching the live data, restore it into a scratch database:

```bash
docker compose -f thingsboard/docker-compose.yml exec -T postgres psql -U postgres -c "CREATE DATABASE tb_restore_test"
docker compose -f thingsboard/docker-compose.yml exec -T postgres pg_restore -U postgres -d tb_restore_test --no-owner < backups/<FILE>.dump
docker compose -f thingsboard/docker-compose.yml exec -T postgres psql -U postgres -d tb_restore_test -tAc "select count(*) from device"
docker compose -f thingsboard/docker-compose.yml exec -T postgres psql -U postgres -c "DROP DATABASE tb_restore_test"
```

(Tested in Phase 0: a 20 MB dump restored with the same device count.)

---

## 4. Safe vs. risky changes

The project's scripts look things up **by name** and log in with the passwords in `.env`.

| Object | Used by | If you rename / delete / change it |
|---|---|---|
| Account `tenant@thingsboard.org` and its password | every script and test | Scripts fail to log in. Put the new password in `.env` (`TB_TENANT_PASSWORD`). |
| Accounts `sysadmin@…`, `customer@…` and their passwords | `scripts/change_tb_passwords.sh`, `tests/phase0.sh` | Phase 0 test fails. Update `.env`. |
| Device `test-sensor-01` (profile `default`) | `scripts/test_telemetry.sh`, base tests | Deleted: run `scripts/create_test_device.sh` (makes a new one and a new token). Renamed: rename it back. |
| Access token of `test-sensor-01` | `.env` `TEST_DEVICE_TOKEN` | Changed in **Manage credentials**: rerun `scripts/create_test_device.sh` to copy the new token into `.env`. |
| Device profile `default` | the test device | Don't delete it. Adding alarm rules is fine. |
| Root rule chain | all telemetry storage | Don't edit unless a phase says so; a broken rule chain silently stops saving telemetry. |
| Container name `thingsboard` | `lab/iot.clab.yml` (ext-container node), `lab/attach-thingsboard.sh` | Don't rename it in `docker-compose.yml`; the lab can no longer attach it. |
| Restarting / recreating the ThingsBoard container (`docker restart thingsboard`, `docker compose up -d` after a compose change, VM reboot) | the lab link 10.100.0.10 | Always safe for data, but the lab link is lost. Run `lab/attach-thingsboard.sh` afterwards (section 5). |

| **The 18 lab devices** (`home-temperature` … `farm-water-flow`, exact list in `sensors/devices.conf`) | sensors (MQTT), dashboards, `scripts/provision_tb.sh`, `tests/phase4.sh` | **Don't rename or delete.** Renamed: dashboards show "no data" for it and the next `provision_tb.sh` creates a second device with the old name and a **new token**. Deleted: its token stops working; `provision_tb.sh` creates it again with a new token, then redeploy the lab (the sensor reads the token at start). |
| Access tokens of the 18 devices | `sensors/tokens/<device>.token` on the server (git-ignored) | Changed in **Manage credentials**: run `scripts/provision_tb.sh` (rewrites the token file), then redeploy the lab. |
| Server attributes `site`, `vlan`, `ip`, `mac`, `sensorType`, `inactivityTimeout` of the 18 devices | device tables on the dashboards, active/inactive detection (30 s) | Changing them by hand is undone by the next `provision_tb.sh`. Edit `sensors/devices.conf` instead. |
| The 16 device profiles (`temperature`, `humidity`, `door`, `lights`, `power-meter`, `vibration`, `motor-temp`, `pressure`, `flow`, `gas-leak`, `smoke`, `moisture`, `soil-ph`, `wind-speed`, `tank-level`, `water-flow`) | the 18 devices | Don't rename or delete (a renamed profile is recreated and the device moved back). Adding alarm rules to them is fine (Phase 7 will). |
| Asset profile `site`, assets `Home`, `Factory`, `Farm` and their `Contains` relations | site grouping (Phase 7 customers) | Don't rename; a renamed asset is recreated by `provision_tb.sh`. |
| Dashboards `IoT lab - Home`, `IoT lab - Factory`, `IoT lab - Farm`, `IoT lab - Overview` | the demo | **Edits in the UI are overwritten** whenever the JSON in `thingsboard/dashboards/` changes and `provision_tb.sh` runs. Change the files (section 6.6) or make a copy under another title for your own experiments. Don't rename them. |

**Safe** at any time: creating your own dashboards, devices, assets and customers;
viewing anything; acknowledging or clearing alarms; demo data (Customer A/B/C, the
demo devices and dashboards) can be deleted if it gets in the way.

Later phases add their own objects (one customer per site, alarm rules); they are added to
this table as they are created.

---

## 5. ThingsBoard and the lab network (Phase 2)

ThingsBoard has two network interfaces:

| Interface | Address | Used by |
|---|---|---|
| eth0 | Docker network `thingsboard_default` (172.18.0.0/16), default route | PostgreSQL; the host's port 8080; `127.0.0.1:1883` for the scripts |
| eth1 | `10.100.0.10/24`, route `10.0.0.0/8 via 10.100.0.1` (r-cloud) | everything inside the lab |

PostgreSQL is **not** in the lab: from the lab, 10.100.0.10:5432 is refused and the
database's Docker IP does not answer.

**Start order** (after a reboot or from scratch):

```bash
cd ~/iot-network-lab
(cd thingsboard && docker compose up -d)          # 1. ThingsBoard first (wait for http://localhost:8080 = 200)
containerlab deploy -t lab/iot.clab.yml --reconfigure   # 2. the lab (plugs eth1 into ThingsBoard)
lab/attach-thingsboard.sh                         # 3. address + route inside ThingsBoard
```

**After ThingsBoard restarts** (or is recreated), its eth1 and r-cloud's eth3 are gone,
because a container restart creates a new network namespace. Data is never affected. Fix:

```bash
cd ~/iot-network-lab && lab/attach-thingsboard.sh    # safe to run any time; it only adds what is missing
```

**Check the attachment:**

```bash
docker run --rm --network container:thingsboard nicolaka/netshoot:v0.17 sh -c "ip -br -4 addr; ip route"
docker exec clab-iot-r-home ping -c 3 -I 10.255.0.1 10.100.0.10
```

Destroying the lab (`containerlab destroy`) does **not** stop or remove ThingsBoard; it
only removes eth1.

From Phase 3 no lab node has a management interface, so the lab reaches ThingsBoard
**only** at 10.100.0.10 through r-cloud. The published port 8080 and `127.0.0.1:1883` are
for the host and your browser, not for sensors.

### 5.1 What the lab may reach since Phase 5

With the security measures on (the default, `security/state.conf`), r-cloud lets only these
through to 10.100.0.10 from the lab: MQTT (1883), MQTT over TLS (8883) and ping, and only from
the site subnets. The web UI and REST API (8080), the edge port 7070 and everything else are
**not reachable from the lab** any more. Nothing changes for you: `http://<VM_IP>:8080` from
your PC, and `localhost:8080` / `127.0.0.1:1883` on the VM, go over ThingsBoard's Docker network
and never pass r-cloud.

Rate limits on r-cloud, per sensor address: 2 new MQTT connections per second (burst 5), at
most 3 open connections, 100 packets per second. A device that hits them sees its connection
attempts time out; the drops are logged (`security/drop-log.sh r-cloud`). A new device in a
site subnet needs no firewall change. ThingsBoard's own settings were not touched.

### 5.2 MQTT over TLS listener (Phase 6)

ThingsBoard listens for MQTT over TLS on **8883** (inside the lab only; not published on the
host) and still for plain MQTT on 1883. Set in `thingsboard/docker-compose.yml` with the
official variables of `thingsboard.yml` (tb-node 4.3.1.9, `transport.mqtt.ssl`):

| Variable | Value |
|---|---|
| `MQTT_SSL_ENABLED` | `true` |
| `MQTT_SSL_BIND_PORT` | `8883` |
| `MQTT_SSL_PROTOCOL` | `TLSv1.2` (default; measured: TLS 1.2 and 1.3 accepted, 1.0 and 1.1 refused) |
| `MQTT_SSL_CREDENTIALS_TYPE` | `PEM` |
| `MQTT_SSL_PEM_CERT` / `MQTT_SSL_PEM_KEY` | `/etc/iot-tls/server.crt` / `server.key` (Docker volume `tb-mqtt-tls`) |

The certificate is signed by the lab CA and valid for `IP:10.100.0.10`. ThingsBoard asks a
client for a certificate but does not require one: a device with an access token logs in over
TLS as before; a device with X.509 credentials logs in with its certificate. Its log shows
`Registered certificate watcher: MQTT SSL Credentials` at start: when the two files change,
it reloads them. There is no UI page for these settings; they are not stored in the database.

From the lab, r-cloud lets 8883 through and, while mqtt-tls is on, drops 1883 from the site
subnets. The host's `127.0.0.1:1883` (tests, `test-sensor-01`) is not affected.

## 6. The lab sensors and dashboards (Phase 4)

The 18 sensor containers send a reading every 5 s over MQTT to 10.100.0.10:1883 (through
the lab routers). `scripts/provision_tb.sh` created everything they need in ThingsBoard:
device profiles, devices with server attributes, site assets and the dashboards. Design and
value ranges: `docs/design.md` ("Sensor telemetry"). Every reading carries the time it was
measured. After an outage the sensors send the missed readings again, so a chart that
showed a gap during the outage fills in by itself once the connection is back (up to 1 hour).

### 6.1 The dashboards and what to check by eye

Open **Dashboards** (`/dashboards`) as tenant and click a title. The time window (top
right, **Time window**) is **Realtime – last 30 minutes**; values update without reloading.

| Dashboard | Contents |
|---|---|
| `IoT lab - Home` | Row 1: one value card per key (8: temperature, humidity, front door, garage door, lights on, brightness, power, energy). Row 2: charts per VLAN: *Climate (VLAN 10)* temperature + humidity (two y-axes), *Security (VLAN 20): doors* as an Open/Closed state chart, *Utilities (VLAN 30)* power + brightness. Row 3: device table. |
| `IoT lab - Factory` | Cards for vibration, motor temperature, pressure, flow, gas, smoke, obscuration. Charts *Machines (VLAN 10)*, *Process (VLAN 20)*, *Safety (VLAN 30)*. Device table. |
| `IoT lab - Farm` | Cards for soil moisture, pH, humidity, wind speed, tank level, water flow. Charts *Soil (VLAN 10)*, *Weather (VLAN 20)*, *Irrigation (VLAN 30)*. Device table. |
| `IoT lab - Overview` | Table of all 18 devices (site, status, last activity, type, VLAN, IP, MAC) and one chart per site: Home temperature, Factory vibration, Farm soil moisture. |

**Checklist** (tick each one; all were validated through the API by
`tests/check_dashboards.py`, but only a person can judge how they look):

- [ ] Each site dashboard opens without error and shows no "No data to display" widget.
- [ ] Every value card shows a number with its unit (°C, %RH, W, kWh, mm/s, bar, L/min,
      ppm, %/m, %VWC, pH, m/s, %) and changes within 5–10 s.
- [ ] Doors, lights and smoke show **words** with a colour, not 0/1: doors *Closed* (green)
      or *OPEN* (red), lights *Off* (grey) or *ON* (amber), smoke *Clear* (green) or *SMOKE* (red).
- [ ] Home *Security (VLAN 20)* shows the two doors as Closed/Open bands; an opening is a
      short *Open* block (they open roughly every 10 min for 10–60 s).
- [ ] Charts with two y-axes show the right unit on each side (for example °C left, %RH right).
- [ ] Each device table lists exactly 6 devices (Overview: 18), Status shows a green
      **● active**, and **Last activity** is a few seconds ago.
- [ ] Cut one sensor off at its switch port:
      `docker exec clab-iot-sw-home ip link set eth2 down` (eth2 = home-humidity). Within
      about a minute (measured: 50–60 s) its Status turns red **● inactive** and its card stops
      changing. `docker exec clab-iot-sw-home ip link set eth2 up` brings it back: active
      again a few seconds later (measured: 4 s). (`/tmp/pause` does NOT make it inactive, see 6.5.)
- [ ] The Farm dashboard: during irrigation (6 min of every 30 min, e.g. :00–:06 and
      :30–:36 UTC) water flow is 20–40 L/min, moisture rises and the tank level drops faster;
      otherwise water flow is 0.
- [ ] The Overview chart lines continue without long gaps. (A gap during an outage should
      fill in after it; reload the page if the chart does not redraw the old part.)

### 6.2 Live data, attributes and active status of one sensor

**Entities → Devices** → click a device (for example `home-temperature`):

- tab **Latest telemetry**: every key with its last value and time (for example
  `temperature`, or `power` and `energy`);
- tab **Attributes**, scope selector **Server attributes**: `site`, `vlan`, `ip`, `mac`,
  `sensorType`, `inactivityTimeout` (30000 ms), and ThingsBoard's own `active`,
  `lastActivityTime`, `lastConnectTime`, `lastDisconnectTime`;
- tab **Relations**, direction **Inbound relations**: `Contains` from its site asset;
- tab **Events**: connection errors, if any.

The device list itself has a **State** column: **Active** / **Inactive**. A device turns
inactive when ThingsBoard has received nothing from it (no reading and no MQTT keepalive)
for `inactivityTimeout` = 30 s; ThingsBoard checks every 60 s, so it can take up to about
90 s to flip. **Entities → Assets** → `Home` → tab **Relations** shows the 6
**Outbound relations** (`Contains`).

From the server, without the UI (prints values, never tokens):

```bash
cd ~/iot-network-lab && . scripts/lib.sh && load_env
python3 tests/tb_query.py fresh 15        # all 18: active flag and age of the oldest key
docker logs --tail 5 clab-iot-home-temperature
```

### 6.3 Add or remove a sensor (end to end)

**Add**, for example a second Home temperature sensor `home-temperature-2` in VLAN 10:

1. `sensors/devices.conf`: add a line (name, site, VLAN, IP, MAC, type), for example
   `home-temperature-2  Home  10  10.1.10.13  02:00:01:10:00:13  temperature`.
   Use a new MAC following the scheme in `docs/design.md`.
2. `sensors/ranges.conf`: add its keys (copy the lines of `home-temperature`, change the
   device name). A new sensor **type** also needs `sensors/types/<type>.awk` (copy one).
3. `configs/switches/sw-home.conf`: give the switch port a VLAN, e.g. `eth8:10` in `ACCESS`
   (eth8 and up are free).
4. `lab/iot.clab.yml`: add the node (copy the `home-temperature` block: group `sensor`,
   token bind `../sensors/tokens/home-temperature-2.token`, env `DEVICE_NAME`,
   `SENSOR_TYPE`, `SENSOR_IP`, `SENSOR_GW`) and a link `sw-home:eth8` ↔
   `home-temperature-2:eth1` with the MAC.
5. `scripts/provision_tb.sh`: creates the device (profile by type), attributes, relation
   to `Home` and the token file. **Run it before deploying** (the token file must exist).
6. Dashboards: `python3 thingsboard/dashboards/build_dashboards.py` then
   `scripts/provision_tb.sh` again. New cards and the table row appear by themselves; to
   put it into a VLAN chart, add it to the `SITES` groups in `build_dashboards.py`.
7. `containerlab deploy -t lab/iot.clab.yml --reconfigure` and `lab/attach-thingsboard.sh`,
   then `tests/phase4.sh` (the tests read the device list from `devices.conf`; Phase 3's
   fixed sensor table and Phase 5 firewall/MAC rules must be extended by hand).

**Remove**: delete its lines from `devices.conf` and `ranges.conf`, its node, link and
switch port; delete the device in ThingsBoard (**Entities → Devices** → tick it →
**Delete devices**; `provision_tb.sh` never deletes anything) and its token file
`sensors/tokens/<name>.token`; rebuild the dashboards, run `provision_tb.sh`, redeploy.

### 6.4 Change the reading interval

All sensors: in `lab/iot.clab.yml`, group `sensor`, change `INTERVAL: "5"` (seconds), then
redeploy and attach. One sensor only: add `INTERVAL: "10"` to that node's `env`. Keep the
device's `inactivityTimeout` at least 3× the interval: change `INACTIVITY_MS` in
`scripts/provision_tb.sh` and run it (or set the server attribute `inactivityTimeout` in ms on
the device). The value generators scale their changes by the interval, so values stay
smooth and in range.

### 6.5 Demo hooks: inject a value, pause a sensor

**Inject** (send one chosen message instead of the next reading, then continue normally):

```bash
docker exec clab-iot-home-temperature sh -c 'echo "{\"temperature\": 35.0}" > /tmp/i && mv /tmp/i /tmp/inject.json'
docker logs --tail 3 clab-iot-home-temperature      # "inject: sending /tmp/inject.json once: ..."
```

The value appears once in **Latest telemetry** and on the dashboard, then normal readings
continue and the file is deleted. Any JSON works (`{"smoke": 1, "obscuration": 4.2}`).
Out-of-range values make `tests/phase4.sh` test 4 fail for the next 10 minutes (it checks
the last 10 minutes); that is intended, they are anomalies.

**Pause** (send nothing, keep the MQTT connection open):

```bash
docker exec clab-iot-home-humidity touch /tmp/pause     # stop
docker exec clab-iot-home-humidity rm /tmp/pause        # resume
```

While paused, mosquitto_pub still sends MQTT keepalive pings every 30 s, and ThingsBoard
counts them as activity, so the device stays **Active** (measured in Phase 4: active for the
whole pause). "Active" therefore means "connected", not "sending data". To see a device become **Inactive**, cut its network instead, for example
its switch port (checklist in 6.1): sw-home eth1–eth6 = temperature, humidity, front door,
garage door, lights, power meter (same order on sw-factory and sw-farm as in
`sensors/devices.conf`).

### 6.7 Device credentials: access token or X.509 certificate (Phase 6)

**See them:** **Entities → Devices**, click the device, then **Manage credentials** in the
device details. The **Device Credentials** dialog shows the **Credentials type**: **Access
token** (the token is shown; never paste it anywhere) or **X.509** (the field **Certificate in
PEM format** holds the device's certificate). With x509 on (the default) all 18 lab sensors
show X.509; `test-sensor-01` keeps its access token.

**Change them by script, not by hand.** `security/x509.sh on` gives every device its own
certificate from `pki/sensors/<device>/client.crt`; `security/x509.sh off` sets each device
back to **the same** access token as before (from `sensors/tokens/`). Both use the REST API
(`GET /api/device/{id}/credentials`, `POST /api/device/credentials`). If you change a sensor's
credentials in the dialog, the sensor can no longer log in until the credentials match what
it uses again; `security/x509.sh on` (or `off`) repairs it.

**Replace a sensor's certificate** (renewal, or the key may be stolen):
`scripts/pki/pki.sh renew <device>` (same key) or `rekey <device>` (new key), then
`security/x509.sh refresh`. ThingsBoard then only knows the new certificate; the old one is
refused at once, and the sensor reconnects with the new one.

**Revoke a sensor's certificate:** ThingsBoard keeps no revocation list. A certificate works
only while it is the device's credentials, so revoking means one of: (a) **Manage
credentials** → type **Access token** with a new random token (the certificate is no longer
accepted), (b) delete the device, or (c) by script `scripts/pki/pki.sh revoke <device>` and
then (a) or (b). ThingsBoard compares the whole certificate, not its name: a different
certificate with the same CN, even from the lab CA, is refused.

**Rotate an access token** (when x509 is off and a token may be known to someone else):
**Manage credentials** → **Access token**, enter a new token, **Save**; then write it into
`sensors/tokens/<device>.token` without replacing the file (`printf '%s\n' "$NEW" > file`, so
the sensor's bind mount sees it). Demo 11 does this by script (`rotate_token` in
`security/lib.sh`).

### 6.6 Rebuild everything from the repo

ThingsBoard state for the lab is fully reproducible from the repo plus `.env`:

```bash
cd ~/iot-network-lab
python3 thingsboard/dashboards/build_dashboards.py   # only if devices.conf / ranges.conf / the script changed
scripts/provision_tb.sh                              # creates what is missing, fixes what differs, 0 changes otherwise
containerlab deploy -t lab/iot.clab.yml --reconfigure && lab/attach-thingsboard.sh   # if tokens changed
```

On an empty ThingsBoard (new database) this recreates profiles, devices, attributes,
assets, relations and dashboards. The devices get **new tokens**, written to
`sensors/tokens/`, so redeploy the lab afterwards. Telemetry history is not in the repo;
restore it from a database backup (3.8) if needed.

## 7. What the project changed in ThingsBoard

| Phase | Date | Change |
|---|---|---|
| Base | 2026-12-20 | Installed with demo data (`LOAD_DEMO=true`). Created device `test-sensor-01` (profile `default`); token in `.env`. |
| 0 | 2026-12-20 | Replaced the default passwords of sysadmin, tenant and customer with random 24-character ones (in `.env`). Default demo logins now return HTTP 401. |
| 1 | 2026-12-20 | No ThingsBoard changes (core network only). |
| 2 | 2026-12-20 | Container renamed to `thingsboard` (recreated; devices, tokens and passwords verified unchanged). Second interface eth1 = 10.100.0.10/24 in the lab with route 10.0.0.0/8 via r-cloud, added from outside by `lab/attach-thingsboard.sh`. No changes to ThingsBoard's own settings, devices or rule chains. |
| 3 | 2026-12-20 | No configuration changes. `tests/phase3.sh` publishes test `temperature` values to `test-sensor-01` from each of the 18 sensor containers over the lab, then resets the latest value to 24.5. |
| 4 | 2026-12-20 | `scripts/provision_tb.sh`: 16 device profiles (one per sensor type, no alarm rules), 18 devices named like the sensor containers with server attributes `site`, `vlan`, `ip`, `mac`, `sensorType`, `inactivityTimeout` = 30000; asset profile `site`, assets `Home`, `Factory`, `Farm` with `Contains` relations to their devices; access tokens copied to `sensors/tokens/` (git-ignored). Dashboards `IoT lab - Home`, `- Factory`, `- Farm`, `- Overview` imported from `thingsboard/dashboards/`. The 18 sensors send telemetry every 5 s, with their own timestamps. `tests/phase4.sh` restarts ThingsBoard once (F4) and injects one value (`temperature` 25.55) into `home-temperature`. No customers, no rule-chain or platform-setting changes. |
| 5 | 2026-12-20 | No ThingsBoard changes. The lab network in front of it changed: from the lab only MQTT (1883/8883) and ping reach 10.100.0.10, with rate limits (section 5.1). Host and Tailscale access to 8080 unchanged. The Phase 5 tests publish one 6000-byte test value (`blob`) to `test-sensor-01`, and the demos stop live data for about 15 s (backfilled by the sensors). |
| 6 | 2026-12-21 | MQTT over TLS listener on 8883 enabled through `MQTT_SSL_*` variables in the compose file; certificate and key from the Docker volume `tb-mqtt-tls` (section 5.2). Container recreated (devices, tokens, data unchanged). With x509 on, the credentials of the 18 sensor devices are their X.509 certificates; `security/x509.sh off` restores the same access tokens. `home-front-door` got a new access token (demo 11 rotates the "stolen" one) and a fake `open = 1` reading at a timestamp ending in .777 (demo 11); client attribute `demo14` on `home-front-door` (demo 14); `tests/phase6.sh` writes and deletes the client attribute `mtu_test` on `home-temperature`. No rule-chain or platform-setting changes. |
