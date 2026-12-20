# IoT network lab

Cloud Computing course project. Containerlab builds a multi-site network (FRR routers,
IoT device containers in separate subnets); the devices send telemetry over MQTT through
that network to ThingsBoard CE (with PostgreSQL) in a "cloud" subnet.

Current state: base environment only (ThingsBoard running, telemetry test, containerlab
smoke test). The real topology is the next step.

## Layout

| Path | What |
|---|---|
| `thingsboard/docker-compose.yml` | ThingsBoard CE 4.3.1.9 + PostgreSQL 18 |
| `lab-test/test.clab.yml` | Two-node containerlab smoke test |
| `scripts/install_base.sh` | Installs Docker, Compose, containerlab (run with sudo) |
| `scripts/create_test_device.sh` | Creates `test-sensor-01`, stores its token in `.env` |
| `scripts/test_telemetry.sh` | End-to-end MQTT → ThingsBoard test |
| `.env.example` | Template for the git-ignored `.env` (secrets) |
| `docs/deployment.md` | Rebuild-from-scratch guide and VM specs |
| `docs/CHANGELOG.md` | Change history |
| `docs/problems.md` | Problems, causes, fixes |
