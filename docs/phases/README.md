# Phases

One file per phase; each holds the summary, explanation, changes, commands, test
results, self-check commands, undo steps and open issues. Full design: `../design.md`.

| # | Phase | Status | Date | Summary |
|---|---|---|---|---|
| 0 | [Prep](phase-00-prep.md) | done | 2026-12-20 | Folder layout, design doc, ThingsBoard guide, images pinned (FRR 10.7.1), demo passwords replaced, resource baseline. |
| 1 | [Core network](phase-01-core-network.md) | done | 2026-12-20 | 6 FRR routers, 7 links, OSPF area 0 (1 s / 4 s); failover 0.2 s (link down) / 3.4 s (silent). L5 cost changed 100 → 25. |
| 2 | [Cloud attachment](phase-02-cloud-attachment.md) | done | 2026-12-20 | ThingsBoard at 10.100.0.10 behind r-cloud (ext-container + netshoot helper); MQTT only via the lab routers; PostgreSQL private; `lab/attach-thingsboard.sh` recovers after restarts. |
| 3 | [Sites](phase-03-sites.md) | done | 2026-12-20 | 3 VLAN switches, 18 sensors (fixed MACs), 802.1Q trunks, router-on-a-stick; no lab node has a management interface (back door closed). |
| 4 | [Sensors sending data](phase-04-sensors-data.md) | done | 2026-12-20 | 18 sensors send every 5 s over one MQTT connection each; idempotent provisioning (profiles, devices, assets, tokens, 4 dashboards); failover with real data: no reading lost in F1–F4 thanks to client timestamps and a resend backlog. |
| 5 | [Security: network](phase-05-security-network.md) | done | 2026-12-21 | Nine on/off measures (VLAN ACL + source check, site isolation, dead VLAN, MAC allowlist, drop logging, passive OSPF, OSPF HMAC-SHA256, cloud default-deny, rate limits), MSS baseline, 10 before/after demos; all on by default, F1–F4 unchanged. |
| 6 | [Security: encryption](phase-06-security-encryption.md) | done | 2026-12-21 | Lab PKI (EC P-256); MQTT over TLS on 8883 (TLS 1.2/1.3) with plain 1883 blocked from the lab; X.509 certificate per sensor instead of tokens; WireGuard tunnels site routers ↔ r-cloud between loopbacks (policy routing, MTU 1420); demos 11, 12, 14; switching causes one spread reconnect per sensor, no data loss; all on by default. |
| 7 | [Security: application](phase-07-security-application.md) | done | 2026-12-21 | ThingsBoard customers per site (own users, tenant-only overview), per-device message rate limits (session closed over the limit; sensors resend their backlog paced), 41 alarm rules (offline, thresholds, invalid data) with dashboard alarm tables, password policy + lockout, switch port isolation; revoke (ThingsBoard ends the live session at once) and quarantine actions; demos 13, 15–20; all on by default. |
| 8 | Demo packaging | not started | | Demo scripts and presentation story. |

Run every phase's tests: `tests/run_all.sh`.
