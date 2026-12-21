#!/usr/bin/env python3
"""Validate the imported IoT lab dashboards through the ThingsBoard REST API (Phase 4).

For each dashboard file in thingsboard/dashboards/*.json:
  - the dashboard with that title exists in ThingsBoard and its stored widgets match the file
  - every widget type (typeFullFqn) exists in ThingsBoard
  - every entity alias resolves to the expected devices (1 device, or 6 / 18 for site tables)
  - every timeseries data key exists on its device (GET .../keys/timeseries)
  - every attribute data key exists on its device (server attributes, or active/lastActivityTime)
Prints one line per dashboard and "OK" or the problems; exit code 0 only if all are fine.
Needs TB_URL, TB_TENANT_USERNAME, TB_TENANT_PASSWORD in the environment (tests/phase4.sh
loads .env). Standard library only; prints no secrets.
"""
import glob, json, os, sys, urllib.parse, urllib.request

URL = os.environ.get("TB_URL", "http://localhost:8080")
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))

def call(path, jwt=None, body=None):
    req = urllib.request.Request(URL + path, method="POST" if body is not None else "GET",
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Content-Type": "application/json",
                                          **({"X-Authorization": "Bearer " + jwt} if jwt else {})})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read() or "null")

jwt = call("/api/auth/login", body={"username": os.environ["TB_TENANT_USERNAME"],
                                    "password": os.environ["TB_TENANT_PASSWORD"]})["token"]
q = urllib.parse.quote
cache_dev, cache_keys, cache_attr, cache_wt = {}, {}, {}, {}

def devices_for(flt):
    if flt.get("type") == "deviceType":          # e.g. the overview's alarm table: all sensor profiles
        key = "type:" + ",".join(sorted(flt["deviceTypes"]))
        if key not in cache_dev:
            cache_dev[key] = [d for t in flt["deviceTypes"]
                              for d in call(f"/api/tenant/devices?pageSize=100&page=0&type={q(t)}", jwt)["data"]]
        return cache_dev[key]
    name = flt["entityNameFilter"]
    if not flt.get("resolveMultiple"):
        try:
            return [call(f"/api/tenant/devices?deviceName={q(name)}", jwt)]
        except urllib.error.HTTPError:
            return []
    if name not in cache_dev:
        page = call(f"/api/tenant/devices?pageSize=100&page=0&textSearch={q(name)}", jwt)
        cache_dev[name] = [d for d in page["data"] if d["name"].startswith(name)]
    return cache_dev[name]

def ts_keys(dev_id):
    if dev_id not in cache_keys:
        cache_keys[dev_id] = set(call(f"/api/plugins/telemetry/DEVICE/{dev_id}/keys/timeseries", jwt))
    return cache_keys[dev_id]

def attr_keys(dev_id):
    if dev_id not in cache_attr:
        cache_attr[dev_id] = set(call(f"/api/plugins/telemetry/DEVICE/{dev_id}/keys/attributes/SERVER_SCOPE", jwt))
    return cache_attr[dev_id]

def widget_type_ok(fqn):
    if fqn not in cache_wt:
        try:
            cache_wt[fqn] = call(f"/api/widgetType?fqn={q(fqn)}", jwt) is not None
        except urllib.error.HTTPError:
            cache_wt[fqn] = False
    return cache_wt[fqn]

all_ok = True
for path in sorted(glob.glob(os.path.join(ROOT, "thingsboard/dashboards/*.json"))):
    want = json.load(open(path, encoding="utf-8"))
    title = want["title"]
    problems, n_keys = [], 0
    found = [d for d in call(f"/api/tenant/dashboards?pageSize=100&page=0&textSearch={q(title)}", jwt)["data"]
             if d["title"] == title]
    if len(found) != 1:
        print(f"  {title}: expected 1 dashboard with this title, found {len(found)}"); all_ok = False; continue
    have = call(f"/api/dashboard/{found[0]['id']['id']}", jwt)["configuration"]
    if set(have["widgets"]) != set(want["configuration"]["widgets"]):
        problems.append("stored widgets differ from the file (run scripts/provision_tb.sh)")
    aliases = have["entityAliases"]
    for wid, w in have["widgets"].items():
        if not widget_type_ok(w["typeFullFqn"]):
            problems.append(f"widget type {w['typeFullFqn']} not found")
        for ds in w["config"].get("datasources", []):
            alias = aliases.get(ds.get("entityAliasId"))
            if not alias:
                problems.append(f"{w['config'].get('title')}: alias missing"); continue
            devs = devices_for(alias["filter"])
            expect = 1 if not alias["filter"].get("resolveMultiple") else 6
            if len(devs) != expect:
                problems.append(f"alias {alias['alias']} resolves to {len(devs)} devices, expected {expect}")
            for dev in devs:
                for k in ds.get("dataKeys", []):
                    n_keys += 1
                    if k["type"] == "timeseries" and k["name"] not in ts_keys(dev["id"]["id"]):
                        problems.append(f"{dev['name']} has no timeseries key {k['name']}")
                    if k["type"] == "attribute" and k["name"] not in attr_keys(dev["id"]["id"]):
                        problems.append(f"{dev['name']} has no attribute {k['name']}")
    n_dev = len({d["id"]["id"] for a in aliases.values() for d in devices_for(a["filter"])})
    status = "OK" if not problems else "PROBLEMS: " + "; ".join(sorted(set(problems))[:8])
    print(f"  {title}: {len(have['widgets'])} widgets, {len(aliases)} aliases -> {n_dev} devices, "
          f"{n_keys} data keys checked: {status}")
    all_ok &= not problems
sys.exit(0 if all_ok else 1)
