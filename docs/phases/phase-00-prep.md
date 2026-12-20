# Phase 0 — Prep

**Status:** done · **Date:** 2026-12-20

## 1. Summary

Phase 0 got the repo and the server ready for the real network: the folder layout for
the coming phases, the full target design in `docs/design.md`, a ThingsBoard user guide,
and the container images pinned. The three public ThingsBoard demo passwords were
replaced with random ones stored only in `.env`, and the current RAM / disk / container
usage was recorded as a baseline.

## 2. Plain-language explanation

**Why a prep phase?** The later phases add many files (router configs, sensor scripts,
security toggles, demo scripts, tests). Creating the folders and the design document
first means every later phase has an agreed place to put things and an agreed target to
build towards.

**Folders.** `lab/` will hold the containerlab topology file (`iot.clab.yml`), which
describes every container in the network and how they are wired. `configs/frr/` holds
one folder per router with its configuration. `sensors/`, `security/`, `demos/` and
`tests/` hold the sensor programs, the security on/off switches, the presentation demos
and the automated tests. `docs/phases/` holds one readable record per phase (this file).

**Pinning images.** A container *image* is the read-only template a container starts
from, identified by a name and a *tag* (for example `alpine:3.22`). Tags like `latest`
change over time, so a lab built today could behave differently next month. *Pinning*
means always naming an exact version, so a rebuild gives the same result.
The images are:

| Image | Used for |
|---|---|
| `quay.io/frrouting/frr:10.7.1` | the 6 routers. FRR (Free Range Routing) is open-source routing software (OSPF, BGP, …) that turns a Linux container into a router. 10.7.1 was the newest stable 10.x release on 2026-12-20. |
| `alpine:3.22` | small Linux containers: switches and sensors (Phase 3), smoke test |
| `eclipse-mosquitto:2` | `mosquitto_pub`, the MQTT client the sensors use |

**Default passwords.** ThingsBoard's demo accounts ship with passwords everyone knows
(`sysadmin`, `tenant`, `customer`). Anyone who can reach port 8080 could log in. They are
now replaced by random 24-character passwords. The script generates each password
directly into `.env` (a git-ignored file readable only by the owner), so the passwords
never appear on screen, in logs or in git. It uses ThingsBoard's REST API: log in with
the old password to get a *JWT* (a temporary login token), then call
`/api/auth/changePassword`.

**Baseline.** Recording RAM, disk and container usage now lets later phases show what
each addition costs (the VM has only 3.8 GiB RAM and no swap).

**ThingsBoard guide.** `docs/thingsboard-guide.md` is a manual for doing things by hand
in the web UI: logging in, where each menu is, common tasks, backup/restore, and what
not to rename or delete. Its menu names were taken from the running 4.3.1.9 UI itself.

## 3. Changes

| File | Change | What it does |
|---|---|---|
| `lab/`, `configs/frr/`, `sensors/`, `security/`, `demos/`, `tests/`, `docs/phases/` | added (with `.gitkeep`) | Folder layout for later phases. |
| `docs/design.md` | added | Full target design: topology, addressing, link plan, phases, security measures, build rules. |
| `docs/IoT network lab security plan.docx` | added | The original security plan the design comes from. |
| `.env.example` | modified | Placeholders for `TB_SYSADMIN_*`, `TB_TENANT_*`, `TB_CUSTOMER_*`. |
| `.gitignore` | modified | Also ignores `backups/` (database dumps contain tokens). |
| `scripts/change_tb_passwords.sh` | added | Replaces the 3 demo passwords with random ones from `.env`; idempotent; never prints them. |
| `tests/lib.sh` | added | PASS/FAIL helpers shared by the test scripts. |
| `tests/phase0.sh` | added | Phase 0 checks (layout, docs, passwords, images, no secrets in git). |
| `tests/base.sh` | added | Re-runs the base tests: telemetry test and containerlab smoke test. |
| `tests/run_all.sh` | added | Runs all test suites in order with a summary. |
| `docs/thingsboard-guide.md` | added | ThingsBoard user manual (standing rule 2). |
| `docs/phases/README.md`, `docs/phases/phase-00-prep.md` | added | Phase index and this record. |
| `docs/CHANGELOG.md`, `docs/deployment.md` | modified | New entry; image pins, password step, test runner. |

`.env` on the server (not in git) gained `TB_SYSADMIN_PASSWORD`, `TB_CUSTOMER_PASSWORD`
and a new value for `TB_TENANT_PASSWORD`.

## 4. Commands run

```bash
# Find the newest stable FRR 10.x tag (on the PC)
curl -fsS "https://quay.io/api/v1/repository/frrouting/frr/tag/?limit=100&onlyActiveTags=true"   # -> 10.7.1

# On the server, in ~/iot-network-lab
docker pull quay.io/frrouting/frr:10.7.1
docker pull alpine:3.22
docker pull eclipse-mosquitto:2
mkdir -p lab configs/frr sensors security demos tests docs/phases
git commit   # "Phase 0: repo layout, design doc and security plan"

scripts/change_tb_passwords.sh        # run twice: 1st changes all 3, 2nd skips all 3
for u in sysadmin tenant customer; do
  curl -s -o /dev/null -w "%{http_code}\n" -X POST http://localhost:8080/api/auth/login \
    -H 'Content-Type: application/json' -d "{\"username\":\"$u@thingsboard.org\",\"password\":\"$u\"}"
done                                   # 401 401 401
scripts/test_telemetry.sh 24.5         # scripts still log in from .env
git commit   # "Phase 0: replace ThingsBoard demo passwords"

# Baseline
free -h; df -h /; docker stats --no-stream

# Backup/restore check for the guide (scratch database, live data untouched)
docker compose -f thingsboard/docker-compose.yml exec -T postgres pg_dump -U postgres -Fc thingsboard > backups/<FILE>.dump
docker compose -f thingsboard/docker-compose.yml exec -T postgres psql -U postgres -c "CREATE DATABASE tb_restore_test"
docker compose -f thingsboard/docker-compose.yml exec -T postgres pg_restore -U postgres -d tb_restore_test --no-owner < backups/<FILE>.dump
docker compose -f thingsboard/docker-compose.yml exec -T postgres psql -U postgres -c "DROP DATABASE tb_restore_test"

tests/phase0.sh
tests/base.sh
```

## 5. Test results

| Test | Expected | Actual | Result |
|---|---|---|---|
| 10 folders exist | all present | all present | PASS |
| 7 docs exist and not empty | all present | all present | PASS |
| Default login sysadmin / sysadmin | HTTP 401 | 401 | PASS |
| Default login tenant / tenant | HTTP 401 | 401 | PASS |
| Default login customer / customer | HTTP 401 | 401 | PASS |
| sysadmin, tenant, customer log in with `.env` passwords | HTTP 200 ×3 | 200 ×3 | PASS |
| Password script is idempotent | 2nd run skips all 3 | skipped all 3 | PASS |
| Images frr:10.7.1, alpine:3.22, eclipse-mosquitto:2 present | present | present | PASS |
| No `.env`/key files tracked; no `.env` secret value in tracked files | none | none | PASS |
| Base: `scripts/test_telemetry.sh 24.5` | 6 passed | 6 passed, 0 failed | PASS |
| Base: containerlab smoke test (deploy, ping, destroy) | ping OK, nothing left | ping OK, nothing left | PASS |
| Backup restored into scratch DB | same device count | 10 = 10 | PASS |

`tests/phase0.sh`: **28 passed, 0 failed**. `tests/base.sh`: **4 passed, 0 failed**.

### Baseline resources (2026-12-20 15:39, ThingsBoard + PostgreSQL running, no lab)

```
               total        used        free      shared  buff/cache   available
Mem:           3.8Gi       1.6Gi       162Mi        68Mi       2.4Gi       2.2Gi
Swap:             0B          0B          0B

Filesystem      Size  Used Avail Use% Mounted on
/dev/vda1        48G  6.6G   41G  14% /

NAME                           CPU %     MEM USAGE / LIMIT     MEM %
thingsboard-thingsboard-ce-1   1.18%     1.012GiB / 3.824GiB   26.48%
thingsboard-postgres-1         5.74%     138.6MiB / 3.824GiB   3.54%
```

## 6. How to check it yourself

```bash
ssh <VM_USER>@<VM_IP>
cd ~/iot-network-lab
tests/phase0.sh                      # expect "Phase 0: 28 passed, 0 failed"
tests/base.sh                        # expect "Base: 4 passed, 0 failed"
docker images | grep -E 'frr|alpine|mosquitto'
grep '^TB_.*_PASSWORD=' .env         # shows the new passwords (only on the server)
```

Then open `http://<VM_IP>:8080` and try `tenant@thingsboard.org` / `tenant`: it must be
refused. Log in with the password from `.env` instead.

## 7. How to undo it

- **Passwords:** log in with the `.env` password, avatar → Account → Security →
  Change Password back to the old one, and set the same value in `.env`. (Not recommended.)
- **Folders and docs:** `git revert <commit>` for the Phase 0 commits
  (`git log --oneline` lists them), or delete the folders.
- **Images:** `docker image rm quay.io/frrouting/frr:10.7.1` (only once no lab uses it).

## 8. Problems and open issues

- No errors in this phase.
- **Open (Phase 5):** the FRR 10.7.1 image has `ip` and `tc` but **no** `iptables`,
  `nft` or `conntrack`. The firewall measures (and `conntrack -F` on every toggle) need
  them on the site routers and r-cloud. Phase 5 must either install them into the
  router containers or build a small derived image; to be decided then.
- **Open:** the VM user password was shared in chat earlier; the user will change it with `passwd`.
- **Open:** no swap yet (the user will add it later). Available RAM is 2.2 GiB before the lab.
