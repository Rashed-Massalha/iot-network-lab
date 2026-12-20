#!/usr/bin/env python3
"""ThingsBoard REST queries for tests/phase4.sh (standard library only, prints no secrets).

  tb_query.py fresh MAX_AGE_S             every key of every lab device newer than MAX_AGE_S;
                                          device 'active' attribute is true
  tb_query.py ranges WINDOW_S             every value of the last WINDOW_S seconds is inside
                                          sensors/ranges.conf (prints counts per device)
  tb_query.py gaps START_MS END_MS [DEV]  per device: largest gap between consecutive readings
                                          (first key of the device) inside [START, END],
                                          and the readings count
  tb_query.py points DEV KEY START_MS END_MS   timestamps and values (one per line)
  tb_query.py active DEV                  value of the device's 'active' server attribute
  tb_query.py attr KEY [DEV...]           per device: value of a server attribute
  tb_query.py landed AFTER_MS TIMEOUT_S [DEV...]   polls until each device has a reading MEASURED
                                          after AFTER_MS; prints "device seconds" = when it
                                          was first visible in ThingsBoard, relative to AFTER_MS
                                          (the readings carry the sensor's own timestamps, so a
                                          timestamp alone does not say when a reading arrived)

Devices and keys come from sensors/devices.conf and sensors/ranges.conf.
Needs TB_URL, TB_TENANT_USERNAME, TB_TENANT_PASSWORD in the environment.
"""
import json, os, sys, time, urllib.parse, urllib.request
from concurrent.futures import ThreadPoolExecutor

URL = os.environ.get("TB_URL", "http://localhost:8080")
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))

def rows(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return [l.split() for l in f if l.strip() and not l.lstrip().startswith("#")]

DEVICES = [r[0] for r in rows("sensors/devices.conf")]
RANGES = {}
for r in rows("sensors/ranges.conf"):
    RANGES.setdefault(r[0], {})[r[1]] = (float(r[2]), float(r[3]))

def call(path, body=None, jwt=None):
    req = urllib.request.Request(URL + path, method="POST" if body is not None else "GET",
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Content-Type": "application/json",
                                          **({"X-Authorization": "Bearer " + jwt} if jwt else {})})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read() or "null")

JWT = call("/api/auth/login", {"username": os.environ["TB_TENANT_USERNAME"],
                               "password": os.environ["TB_TENANT_PASSWORD"]})["token"]
_ids = {}
def dev_id(name):
    if name not in _ids:
        _ids[name] = call(f"/api/tenant/devices?deviceName={urllib.parse.quote(name)}", jwt=JWT)["id"]["id"]
    return _ids[name]

def series(dev, keys, start, end, limit=50000):
    q = urllib.parse.urlencode({"keys": ",".join(keys), "startTs": int(start), "endTs": int(end),
                                "limit": limit, "agg": "NONE", "orderBy": "ASC"})
    return call(f"/api/plugins/telemetry/DEVICE/{dev_id(dev)}/values/timeseries?{q}", jwt=JWT)

def attr(dev, key):
    v = call(f"/api/plugins/telemetry/DEVICE/{dev_id(dev)}/values/attributes/SERVER_SCOPE?keys={key}", jwt=JWT)
    return v[0]["value"] if v else None

def now_ms():
    return int(time.time() * 1000)

cmd, args = sys.argv[1], sys.argv[2:]
rc = 0
if cmd == "fresh":
    max_age = float(args[0]); now = now_ms(); bad = []
    for d in DEVICES:
        latest = call(f"/api/plugins/telemetry/DEVICE/{dev_id(d)}/values/timeseries?keys={','.join(RANGES[d])}", jwt=JWT)
        now = now_ms()
        ages = {k: (now - latest[k][0]["ts"]) / 1000 if latest.get(k) else 1e9 for k in RANGES[d]}
        act = attr(d, "active")
        worst = max(ages.values())
        if worst > max_age or act is not True:
            bad.append(f"{d}(active={act}, oldest key {worst:.0f}s)")
        print(f"{d} active={json.dumps(act)} oldest_key_age={worst:.1f}s")
    if bad:
        print("BAD: " + " ".join(bad)); rc = 1
elif cmd == "ranges":
    end = now_ms(); start = end - int(float(args[0]) * 1000); total = 0; bad = []
    for d in DEVICES:
        data = series(d, list(RANGES[d]), start, end)
        n = 0
        for k, (lo, hi) in RANGES[d].items():
            for p in data.get(k, []):
                n += 1; v = float(p["value"])
                if not lo <= v <= hi:
                    bad.append(f"{d}.{k}={v}@{p['ts']}")
        total += n
        print(f"{d} values={n}")
    print(f"TOTAL {total} values, {len(bad)} out of range" + (": " + " ".join(bad[:10]) if bad else ""))
    rc = 1 if bad or total == 0 else 0
elif cmd == "gaps":
    start, end = int(args[0]), int(args[1]); devs = args[2:] or DEVICES
    for d in devs:
        k = next(iter(RANGES[d]))
        ts = [p["ts"] for p in series(d, [k], start, end).get(k, [])]
        gaps = [(b - a) / 1000 for a, b in zip(ts, ts[1:])]
        maxgap = max(gaps) if gaps else (end - start) / 1000
        at = ts[gaps.index(maxgap)] if gaps else start
        print(f"{d} maxgap={maxgap:.1f} readings={len(ts)} gap_start_ms={at}")
elif cmd == "points":
    d, k, start, end = args[0], args[1], int(args[2]), int(args[3])
    for p in series(d, [k], start, end).get(k, []):
        print(p["ts"], p["value"])
elif cmd == "attr":                                 # attr KEY [DEV...] -> "device value"
    for d in args[1:] or DEVICES:
        print(d, json.dumps(attr(d, args[0])))
elif cmd == "active":
    print(json.dumps(attr(args[0], "active")))     # true / false / null
elif cmd == "landed":
    after, deadline = int(args[0]), time.time() + float(args[1])
    waiting = list(args[2:] or DEVICES)
    def seen(d):                                     # ms when a new reading was visible, or None
        k = next(iter(RANGES[d]))
        return now_ms() if series(d, [k], after + 1, now_ms() + 1000, limit=1).get(k) else None
    print(f"poll started {(now_ms() - after) / 1000:.1f} s after the reference time", file=sys.stderr)
    with ThreadPoolExecutor(6) as pool:
        while waiting and time.time() < deadline:
            for d, t in list(zip(waiting, pool.map(seen, waiting))):
                if t:
                    print(f"{d} {(t - after) / 1000:.1f}"); waiting.remove(d)
            time.sleep(0.3)
    for d in waiting:
        print(d, "none"); rc = 1
else:
    sys.exit(f"unknown command {cmd}")
sys.exit(rc)
