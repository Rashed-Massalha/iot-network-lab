#!/usr/bin/env python3
"""Builds the ThingsBoard 4.3 alarm rules (calculated fields of type ALARM) of the lab.

Reads configs/thingsboard/alarm-rules.json and sensors/devices.conf and prints one JSON object
per line: {"profile": <device profile>, "name": <alarm type>, "sha": <hash>, "body": <calculated
field without entityId>}. security/tb-alarms.sh loads them; the hash goes into additionalInfo so
an unchanged rule is not saved again.

Usage: scripts/tb_alarm_rules.py            (from the repo root or anywhere)
"""
import hashlib
import json
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OPS = {">": "GREATER", ">=": "GREATER_OR_EQUAL", "<": "LESS", "<=": "LESS_OR_EQUAL", "==": "EQUAL", "!=": "NOT_EQUAL"}


def profiles():
    seen = []
    with open(os.path.join(ROOT, "sensors", "devices.conf"), encoding="utf-8") as f:
        for line in f:
            if line.strip() and not line.lstrip().startswith("#"):
                t = line.split()[5]
                if t not in seen:
                    seen.append(t)
    return seen


def ts_arg(key):
    return {"refEntityKey": {"key": key, "type": "TS_LATEST"}}


def numeric_filter(key, op, value):
    return {"argument": key, "valueType": "NUMERIC", "operation": None,
            "predicates": [{"type": "NUMERIC", "operation": OPS[op],
                            "value": {"staticValue": value, "dynamicValueArgument": None}}]}


def condition(spec):
    """{"all"|"any": [[key, op, value], ...]} -> condition with one filter per comparison."""
    (mode, items), = spec.items()
    return {"type": "SIMPLE", "schedule": None,
            "expression": {"type": "SIMPLE", "operation": "AND" if mode == "all" else "OR",
                           "filters": [numeric_filter(k, o, v) for k, o, v in items]}}


def rule(name, severity, args, create, clear, details):
    return {"name": name, "type": "ALARM", "configurationVersion": 0,
            "configuration": {"type": "ALARM", "arguments": args,
                              "createRules": {severity: {"condition": create, "alarmDetails": details, "dashboardId": None}},
                              "clearRule": {"condition": clear, "alarmDetails": details, "dashboardId": None},
                              "propagate": False, "propagateToOwner": False, "propagateToTenant": False,
                              "propagateRelationTypes": None, "output": None}}


def build():
    with open(os.path.join(ROOT, "configs", "thingsboard", "alarm-rules.json"), encoding="utf-8") as f:
        cfg = json.load(f)
    out = []
    off = cfg["offline"]
    for p in profiles():
        # Device offline: the device state service keeps the server attribute "active"
        # (false after inactivityTimeout without data or keepalive, true again on activity)
        boolean = lambda v: {"type": "SIMPLE", "schedule": None, "expression": {"type": "SIMPLE", "operation": "AND", "filters": [
            {"argument": "active", "valueType": "BOOLEAN", "operation": None,
             "predicates": [{"type": "BOOLEAN", "operation": "EQUAL", "value": {"staticValue": v, "dynamicValueArgument": None}}]}]}}
        out.append((p, rule(off["type"], off["severity"],
                            {"active": {"refEntityKey": {"key": "active", "type": "ATTRIBUTE", "scope": "SERVER_SCOPE"}}},
                            boolean(False), boolean(True), off["details"])))
    for r in cfg["rules"]:
        keys = sorted({k for spec in (r["create"], r["clear"]) for items in spec.values() for k, _, _ in items})
        details = ", ".join(f"{k} = ${{{k}}}" for k in keys)
        out.append((r["profile"], rule(r["type"], r["severity"], {k: ts_arg(k) for k in keys},
                                       condition(r["create"]), condition(r["clear"]), details)))
    inv = cfg["invalid"]
    for p, ranges in inv["ranges"].items():
        bad, good = [], []
        for k, (lo, hi) in ranges.items():
            if lo is not None:
                bad.append([k, "<", lo]); good.append([k, ">=", lo])
            if hi is not None:
                bad.append([k, ">", hi]); good.append([k, "<=", hi])
        details = ", ".join(f"{k} = ${{{k}}}" for k in ranges)
        out.append((p, rule(inv["type"], inv["severity"], {k: ts_arg(k) for k in ranges},
                            condition({"any": bad}), condition({"all": good}), details)))
    for p, body in out:
        sha = hashlib.sha256(json.dumps(body, sort_keys=True).encode()).hexdigest()[:16]
        body["additionalInfo"] = {"iotLab": sha}
        print(json.dumps({"profile": p, "name": body["name"], "sha": sha, "body": body}, separators=(",", ":")))


if __name__ == "__main__":
    build()
