#!/usr/bin/env python3
"""Build the IoT lab dashboards (Phase 4; alarm tables Phase 7) as ThingsBoard dashboard JSON files.

    python3 thingsboard/dashboards/build_dashboards.py      # from the repo root
    scripts/provision_tb.sh                                 # imports/updates them

Writes thingsboard/dashboards/{home,factory,farm,overview}.json. Every widget starts from
ThingsBoard 4.3's own default configuration for that widget type (widget-defaults/*.json,
taken from GET /api/widgetType?fqn=...), and only datasources, titles, units and layout
are set here. Devices, keys, units and labels come from sensors/devices.conf and
sensors/ranges.conf. Entity aliases select devices BY NAME ("entityName" filter), so the
files contain no ThingsBoard IDs and import into any ThingsBoard.
Widget and alias IDs are deterministic (uuid5), so rebuilding unchanged input gives
byte-identical files, and provision_tb.sh skips them.
Standard library only.
"""
import copy, json, os, uuid

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
NS = uuid.UUID("6f1c5b1e-6d8a-4c55-9a43-1a2b3c4d5e6f")

def load_defaults():
    d = {}
    for name in ("value_card", "time_series_chart", "state_chart", "entities_table", "alarms_table"):
        with open(os.path.join(HERE, "widget-defaults", name + ".json"), encoding="utf-8") as f:
            d[name] = json.load(f)
    return d
W = load_defaults()

def rows(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        for line in f:
            if line.strip() and not line.lstrip().startswith("#"):
                yield line.split()

DEVICES = {r[0]: dict(site=r[1], vlan=int(r[2]), ip=r[3], mac=r[4], type=r[5]) for r in rows("sensors/devices.conf")}
KEYS = {}      # device -> [(key, unit, decimals, label)]
for r in rows("sensors/ranges.conf"):
    dev, key, lo, hi, dec, unit = r[:6]
    KEYS.setdefault(dev, []).append(dict(key=key, lo=float(lo), hi=float(hi), dec=int(dec),
                                         unit="" if unit == "-" else unit, label=" ".join(r[6:])))

def uid(*parts):
    return str(uuid.uuid5(NS, "/".join(parts)))

ICONS = {"temperature": "thermostat", "humidity": "water_drop", "open": "door_front", "on": "lightbulb",
         "brightness": "brightness_6", "power": "bolt", "energy": "battery_charging_full",
         "vibration": "vibration", "motorTemp": "device_thermostat", "pressure": "speed", "flow": "waves",
         "gas": "air", "smoke": "local_fire_department", "obscuration": "blur_on", "moisture": "grass",
         "ph": "science", "windSpeed": "air", "tankLevel": "water", "waterFlow": "shower"}
COLORS = ["#2196f3", "#ff9800", "#4caf50", "#e91e63", "#9c27b0", "#00bcd4"]
# 0/1 keys shown as words with a colour (indicator style)
STATES = {"open": ("OPEN", "Closed", "#d32f2f", "#2e7d32"),
          "on": ("ON", "Off", "#f9a825", "#757575"),
          "smoke": ("SMOKE", "Clear", "#d32f2f", "#2e7d32")}

class Dash:
    def __init__(self, dash_id, title):
        self.id, self.title = dash_id, title
        self.widgets, self.layout, self.aliases = {}, {}, {}

    def device_alias(self, dev):
        aid = uid(self.id, "alias", dev)
        self.aliases[aid] = {"id": aid, "alias": dev, "filter": {
            "type": "entityName", "resolveMultiple": False, "entityType": "DEVICE", "entityNameFilter": dev}}
        return aid

    def prefix_alias(self, name, prefix):
        aid = uid(self.id, "alias", name)
        self.aliases[aid] = {"id": aid, "alias": name, "filter": {
            "type": "entityName", "resolveMultiple": True, "entityType": "DEVICE", "entityNameFilter": prefix}}
        return aid

    def profile_alias(self, name, profiles):
        aid = uid(self.id, "alias", name)
        self.aliases[aid] = {"id": aid, "alias": name, "filter": {
            "type": "deviceType", "resolveMultiple": True, "deviceTypes": profiles, "deviceNameFilter": ""}}
        return aid

    def add(self, kind, config, size_x, size_y, row, col, name):
        wid = uid(self.id, "widget", name)
        self.widgets[wid] = {"typeFullFqn": W[kind]["fqn"], "type": W[kind]["type"], "sizeX": size_x,
                             "sizeY": size_y, "row": row, "col": col, "id": wid, "config": config}
        self.layout[wid] = {"sizeX": size_x, "sizeY": size_y, "row": row, "col": col}

    def json(self):
        return {"title": self.title, "configuration": {
            "description": "",
            "widgets": self.widgets,
            "states": {"default": {"name": self.title, "root": True, "layouts": {"main": {
                "widgets": self.layout,
                "gridSettings": {"backgroundColor": "#eeeeee", "columns": 24, "margin": 10, "outerMargin": True,
                                 "backgroundSizeMode": "100%", "autoFillHeight": False,
                                 "mobileAutoFillHeight": False, "mobileRowHeight": 70}}}}},
            "entityAliases": self.aliases,
            "filters": {},
            "timewindow": {"displayValue": "", "selectedTab": 0, "hideInterval": False, "hideAggregation": False,
                           "hideAggInterval": False, "hideTimezone": False,
                           "realtime": {"realtimeType": 0, "timewindowMs": 1800000, "interval": 5000,
                                        "quickInterval": "CURRENT_DAY"},
                           "history": {"historyType": 0, "timewindowMs": 3600000, "interval": 5000},
                           "aggregation": {"type": "NONE", "limit": 25000}},
            "settings": {"stateControllerId": "entity", "showTitle": True, "showDashboardsSelect": True,
                         "showEntitiesSelect": True, "showDashboardTimewindow": True, "showDashboardExport": True,
                         "toolbarAlwaysOpen": True}}}

def data_key(k, color, settings=None, ktype="timeseries"):
    return {"name": k["key"], "type": ktype, "label": k["label"], "color": color, "settings": settings or {},
            "units": k["unit"] or None, "decimals": k["dec"], "_hash": 0.5,
            "aggregationType": None, "usePostProcessing": None, "postFuncBody": None}

def value_card(d, dev, k, row, col, w):
    cfg = copy.deepcopy(W["value_card"]["defaultConfig"])
    aid = d.device_alias(dev)
    dk = data_key(k, COLORS[0])
    cfg.update({"title": f"{dev}: {k['label']}", "showTitle": False, "units": k["unit"], "decimals": k["dec"]})
    s = cfg["settings"]
    s["icon"] = ICONS.get(k["key"], "sensors")
    s["iconColor"] = {"type": "constant", "color": "#5469FF", "colorFunction": ""}
    s["valueColor"] = {"type": "constant", "color": "rgba(0, 0, 0, 0.87)", "colorFunction": ""}
    s["labelFont"]["size"] = 13
    s["valueFont"]["size"] = 34
    if k["key"] in STATES:
        on_txt, off_txt, on_col, off_col = STATES[k["key"]]
        dk["usePostProcessing"] = True
        dk["postFuncBody"] = f"return value == 1 ? '{on_txt}' : '{off_txt}';"
        fn = f"return (value == 1 || value === '{on_txt}') ? '{on_col}' : '{off_col}';"
        s["valueColor"] = {"type": "function", "color": off_col, "colorFunction": fn}
        s["iconColor"] = {"type": "function", "color": off_col, "colorFunction": fn}
        cfg["units"] = ""
    # card label = device + key, so every card says which sensor it is
    dk["label"] = f"{dev.split('-', 1)[1]}: {k['label']}"
    cfg["datasources"] = [{"type": "entity", "name": None, "entityAliasId": aid, "filterId": None,
                           "dataKeys": [dk], "alarmFilterConfig": {"statusList": ["ACTIVE"]}}]
    d.add("value_card", cfg, w, 3, row, col, f"card/{dev}/{k['key']}")

def ts_chart(d, title, series, row, col, name):
    """series: [(dev, key-dict)]; up to two different units -> left/right axis."""
    cfg = copy.deepcopy(W["time_series_chart"]["defaultConfig"])
    units = []
    for _, k in series:
        if k["unit"] not in units:
            units.append(k["unit"])
    axes = cfg["settings"]["yAxes"]
    axes["default"]["units"] = units[0] or None
    axes["default"]["label"] = units[0]
    if len(units) > 1:
        right = copy.deepcopy(axes["default"])
        right.update({"id": "right", "order": 1, "position": "right", "units": units[1] or None, "label": units[1]})
        axes["right"] = right
    ds = []
    for i, (dev, k) in enumerate(series):
        axis = "default" if k["unit"] == units[0] else "right"
        ds.append({"type": "entity", "name": None, "entityAliasId": d.device_alias(dev), "filterId": None,
                   "dataKeys": [dict(data_key(k, COLORS[i % len(COLORS)], {"yAxisId": axis}),
                                     label=f"{dev}: {k['label']}")],
                   "alarmFilterConfig": {"statusList": ["ACTIVE"]}, "latestDataKeys": None})
    cfg.update({"title": title, "showTitle": True, "datasources": ds, "units": None, "decimals": 1})
    d.add("time_series_chart", cfg, 8, 6, row, col, name)

def state_chart(d, title, series, row, col, name, on_label, off_label):
    cfg = copy.deepcopy(W["state_chart"]["defaultConfig"])
    base_settings = cfg["datasources"][0]["dataKeys"][0]["settings"]
    cfg["settings"]["states"] = [
        {"label": off_label, "value": 0, "sourceType": "constant", "sourceValue": 0},
        {"label": on_label, "value": 1, "sourceType": "constant", "sourceValue": 1}]
    ds = []
    for i, (dev, k) in enumerate(series):
        dk = dict(data_key(k, COLORS[i % len(COLORS)], copy.deepcopy(base_settings)), label=f"{dev}: {k['label']}")
        ds.append({"type": "entity", "name": None, "entityAliasId": d.device_alias(dev), "filterId": None,
                   "dataKeys": [dk], "alarmFilterConfig": {"statusList": ["ACTIVE"]}, "latestDataKeys": None})
    cfg.update({"title": title, "showTitle": True, "datasources": ds})
    d.add("state_chart", cfg, 8, 6, row, col, name)

ACTIVE_CELL = ("return (value === true || value === 'true') ? "
               "'<span style=\"color:#2e7d32;font-weight:500\">&#9679; active</span>' : "
               "'<span style=\"color:#c62828;font-weight:500\">&#9679; inactive</span>';")
TIME_CELL = "return value ? new Date(Number(value)).toLocaleString() : '';"

def device_table(d, title, aliases, row, col, w, h, name, with_site=False):
    cfg = copy.deepcopy(W["entities_table"]["defaultConfig"])
    def attr(key, label, cell=None):
        dk = {"name": key, "type": "attribute", "label": label, "color": "#2196f3", "_hash": 0.5,
              "settings": {"columnWidth": "0px", "useCellStyleFunction": False, "cellStyleFunction": "",
                           "useCellContentFunction": bool(cell), "cellContentFunction": cell or ""},
              "units": None, "decimals": None, "aggregationType": None, "usePostProcessing": None, "postFuncBody": None}
        return dk
    keys = ([attr("site", "Site")] if with_site else []) + [
        attr("active", "Status", ACTIVE_CELL), attr("lastActivityTime", "Last activity", TIME_CELL),
        attr("sensorType", "Type"), attr("vlan", "VLAN"), attr("ip", "IP"), attr("mac", "MAC")]
    cfg["datasources"] = [{"type": "entity", "name": None, "entityAliasId": a, "filterId": None,
                           "dataKeys": copy.deepcopy(keys), "alarmFilterConfig": {"statusList": ["ACTIVE"]}}
                          for a in aliases]
    cfg["title"] = title
    cfg["settings"].update({"entitiesTitle": title, "displayEntityName": True, "displayEntityLabel": True,
                            "entityNameColumnTitle": "Device", "entityLabelColumnTitle": "Label",
                            "defaultPageSize": 20, "defaultSortOrder": "entityName", "displayPagination": True})
    d.add("entities_table", cfg, w, h, row, col, name)

def alarm_table(d, title, alias, row, col, w, h, name):
    """Phase 7: active alarms of the devices in the alias (alarm rules: security/tb-alarms.sh)."""
    cfg = copy.deepcopy(W["alarms_table"]["defaultConfig"])
    src = cfg["alarmSource"]
    src.update({"type": "entity", "entityAliasId": alias, "name": "alarms", "filterId": None})
    src["dataKeys"] = [k for k in src["dataKeys"] if k["name"] != "assignee"]
    for i, k in enumerate(src["dataKeys"]):
        k["_hash"] = round(0.1 + i / 10, 2)          # deterministic output
    cfg.update({"title": title, "showTitle": True, "alarmStatusList": ["ACTIVE"], "alarmSearchStatus": "ACTIVE",
                "alarmFilterConfig": {"statusList": ["ACTIVE"]}})
    cfg["settings"].update({"alarmsTitle": title, "entitiesTitle": title, "allowAcknowledgment": True,
                            "allowClear": True, "allowAssign": False, "defaultPageSize": 10})
    d.add("alarms_table", cfg, w, h, row, col, name)

def key(dev, k):
    return next(x for x in KEYS[dev] if x["key"] == k)

SITES = {
    "Home": dict(prefix="home-", groups=[
        ("Climate (VLAN 10)", "ts", [("home-temperature", "temperature"), ("home-humidity", "humidity")]),
        ("Security (VLAN 20): doors", "state", [("home-front-door", "open"), ("home-garage-door", "open")], "Open", "Closed"),
        ("Utilities (VLAN 30)", "ts", [("home-power-meter", "power"), ("home-lights", "brightness")])]),
    "Factory": dict(prefix="factory-", groups=[
        ("Machines (VLAN 10)", "ts", [("factory-vibration", "vibration"), ("factory-motor-temp", "motorTemp")]),
        ("Process (VLAN 20)", "ts", [("factory-pressure", "pressure"), ("factory-flow", "flow")]),
        ("Safety (VLAN 30)", "ts", [("factory-gas-leak", "gas"), ("factory-smoke", "obscuration")])]),
    "Farm": dict(prefix="farm-", groups=[
        ("Soil (VLAN 10)", "ts", [("farm-moisture", "moisture"), ("farm-soil-ph", "ph")]),
        ("Weather (VLAN 20)", "ts", [("farm-humidity", "humidity"), ("farm-wind-speed", "windSpeed")]),
        ("Irrigation (VLAN 30)", "ts", [("farm-tank-level", "tankLevel"), ("farm-water-flow", "waterFlow")])]),
}

def site_dashboard(site, spec):
    d = Dash(site.lower(), f"IoT lab - {site}")
    cards = [(dev, k) for dev, v in DEVICES.items() if v["site"] == site for k in KEYS[dev]]
    w = 24 // len(cards)
    for i, (dev, k) in enumerate(cards):
        value_card(d, dev, k, 0, i * w, w)
    for i, g in enumerate(spec["groups"]):
        series = [(dev, key(dev, k)) for dev, k in g[2]]
        if g[1] == "ts":
            ts_chart(d, g[0], series, 3, i * 8, f"chart/{i}")
        else:
            state_chart(d, g[0], series, 3, i * 8, f"chart/{i}", g[3], g[4])
    devs = d.prefix_alias(f"{site} devices", spec["prefix"])
    device_table(d, f"{site} devices", [devs], 9, 0, 24, 6, "table")
    alarm_table(d, f"{site}: active alarms", devs, 15, 0, 24, 6, "alarms")
    return d

def overview():
    d = Dash("overview", "IoT lab - Overview")
    device_table(d, "All sensors (18)", [d.prefix_alias(f"{s} devices", v["prefix"]) for s, v in SITES.items()],
                 0, 0, 24, 9, "table", with_site=True)
    ts_chart(d, "Home: temperature", [("home-temperature", key("home-temperature", "temperature"))], 9, 0, "chart/home")
    ts_chart(d, "Factory: vibration", [("factory-vibration", key("factory-vibration", "vibration"))], 9, 8, "chart/factory")
    ts_chart(d, "Farm: soil moisture", [("farm-moisture", key("farm-moisture", "moisture"))], 9, 16, "chart/farm")
    profiles = sorted({v["type"] for v in DEVICES.values()})
    alarm_table(d, "Active alarms (all sites)", d.profile_alias("All sensors", profiles), 15, 0, 24, 6, "alarms")
    return d

def main():
    out = {s.lower(): site_dashboard(s, v) for s, v in SITES.items()}
    out["overview"] = overview()
    for name, d in out.items():
        path = os.path.join(HERE, name + ".json")
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            json.dump(d.json(), f, indent=1, ensure_ascii=False, sort_keys=True)
            f.write("\n")
        print(f"{path}: {len(d.widgets)} widgets, {len(d.aliases)} aliases")

if __name__ == "__main__":
    main()
