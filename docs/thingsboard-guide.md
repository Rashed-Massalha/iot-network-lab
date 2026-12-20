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

**Safe** at any time: creating your own dashboards, devices, assets and customers;
viewing anything; acknowledging or clearing alarms; demo data (Customer A/B/C, the
demo devices and dashboards) can be deleted if it gets in the way.

Later phases will add their own objects (18 sensor devices, one customer per site,
alarm rules); they are added to this table as they are created.

---

## 5. What the project changed in ThingsBoard

| Phase | Date | Change |
|---|---|---|
| Base | 2026-12-20 | Installed with demo data (`LOAD_DEMO=true`). Created device `test-sensor-01` (profile `default`); token in `.env`. |
| 0 | 2026-12-20 | Replaced the default passwords of sysadmin, tenant and customer with random 24-character ones (in `.env`). Default demo logins now return HTTP 401. |
| 1 | 2026-12-20 | No ThingsBoard changes (core network only). |
