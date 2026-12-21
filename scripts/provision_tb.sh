#!/usr/bin/env bash
# Idempotent ThingsBoard provisioning for the 18 lab sensors (Phase 4).
# Uses the tenant account from .env and the REST API. Safe to run any time: it only creates
# or changes what is missing or different, and prints one line per item
# ("ok" = already as wanted). A second run reports "0 changes".
#
#   1. device profiles: one per sensor type (sensors/devices.conf, column "type")
#   2. devices: named like the containerlab nodes; server attributes site, vlan, ip, mac,
#      sensorType and inactivityTimeout (30000 ms)
#   3. asset profile "site" + assets Home, Factory, Farm, each "Contains" its 6 devices
#   4. tokens: sensors/tokens/<device>.token (git-ignored, mode 600; never printed)
#   5. dashboards: thingsboard/dashboards/*.json (title from the file; the file's sha256 is
#      kept in the dashboard description so unchanged files are skipped)
# Not touched: test-sensor-01, customers (Phase 7), anything not listed above.
#
# Usage: scripts/provision_tb.sh            (from anywhere)
set -euo pipefail
. "$(dirname "$0")/lib.sh"
load_env
cd "$PROJECT_DIR"

DEVICES=sensors/devices.conf
TOKDIR=sensors/tokens
DASHDIR=thingsboard/dashboards
INACTIVITY_MS=30000
JWT="$(tb_login)"
CHANGES=0

# api METHOD PATH [JSON]  -> sets BODY and HTTP (call it directly, not inside $(...))
api() {
  local tmp; tmp="$(mktemp)"
  if [[ $# -ge 3 ]]; then
    HTTP="$(curl -sS -o "$tmp" -w '%{http_code}' -X "$1" "$TB_URL$2" -H "X-Authorization: Bearer $JWT" \
              -H 'Content-Type: application/json' --data-binary @- <<<"$3")"
  else
    HTTP="$(curl -sS -o "$tmp" -w '%{http_code}' -X "$1" "$TB_URL$2" -H "X-Authorization: Bearer $JWT")"
  fi
  BODY="$(cat "$tmp")"; rm -f "$tmp"
}
must() {  # must METHOD PATH [JSON] -> body on stdout; stops the script on HTTP errors
  api "$@"
  if [[ "$HTTP" != 2* ]]; then echo "ERROR: $1 $2 -> HTTP $HTTP: $(jq -r '.message? // .' <<<"$BODY" 2>/dev/null | head -c 300)" >&2; exit 1; fi
  printf '%s' "$BODY"
}
say() { printf '  %-8s %s\n' "$1" "$2"; [[ "$1" == ok ]] || CHANGES=$((CHANGES + 1)); }
urlenc() { jq -rn --arg v "$1" '$v|@uri'; }

# Safety: the token folder must be git-ignored before any token is written.
mkdir -p "$TOKDIR"; chmod 700 "$TOKDIR"
git check-ignore -q "$TOKDIR/x.token" || { echo "ERROR: $TOKDIR is not git-ignored; refusing to write tokens" >&2; exit 1; }

mapfile -t ROWS < <(awk '!/^[[:space:]]*#/ && NF {print $1, $2, $3, $4, $5, $6}' "$DEVICES")
echo "Provisioning ${#ROWS[@]} devices from $DEVICES into $TB_URL"

# ---- 1. device profiles -------------------------------------------------------------
echo "[device profiles]"
declare -A PROFILE_ID
for type in $(printf '%s\n' "${ROWS[@]}" | awk '{print $6}' | sort -u); do
  id="$(must GET "/api/deviceProfiles?pageSize=100&page=0&textSearch=$(urlenc "$type")" \
        | jq -r --arg n "$type" '.data[] | select(.name == $n) | .id.id' | head -1)"
  if [[ -z "$id" ]]; then
    body="$(jq -n --arg n "$type" '{
      name: $n, type: "DEFAULT", transportType: "DEFAULT", provisionType: "DISABLED",
      description: ("IoT lab sensor type " + $n + " (scripts/provision_tb.sh). No alarm rules yet (Phase 7)."),
      profileData: { configuration: {type: "DEFAULT"}, transportConfiguration: {type: "DEFAULT"},
                     provisionConfiguration: {type: "DISABLED", provisionDeviceSecret: null} } }')"
    id="$(must POST /api/deviceProfile "$body" | jq -r '.id.id')"
    say created "profile $type"
  else
    say ok "profile $type"
  fi
  PROFILE_ID[$type]="$id"
done

# ---- 2. devices + server attributes -------------------------------------------------
echo "[devices]"
declare -A DEVICE_ID
for row in "${ROWS[@]}"; do
  read -r name site vlan ip mac type <<<"$row"
  api GET "/api/tenant/devices?deviceName=$(urlenc "$name")"; dev="$BODY"
  if [[ "$HTTP" == 404 ]]; then
    body="$(jq -n --arg n "$name" --arg p "${PROFILE_ID[$type]}" --arg l "$site $type (VLAN $vlan)" \
            '{name: $n, label: $l, deviceProfileId: {entityType: "DEVICE_PROFILE", id: $p}}')"
    dev="$(must POST /api/device "$body")"
    say created "device $name"
  elif [[ "$HTTP" != 200 ]]; then
    echo "ERROR: looking up device $name -> HTTP $HTTP" >&2; exit 1
  elif [[ "$(jq -r '.deviceProfileId.id' <<<"$dev")" != "${PROFILE_ID[$type]}" ]]; then
    dev="$(must POST /api/device "$(jq --arg p "${PROFILE_ID[$type]}" '.deviceProfileId.id = $p' <<<"$dev")")"
    say updated "device $name (profile -> $type)"
  else
    say ok "device $name"
  fi
  id="$(jq -r '.id.id' <<<"$dev")"; DEVICE_ID[$name]="$id"

  want="$(jq -n --arg site "$site" --argjson vlan "$vlan" --arg ip "$ip" --arg mac "$mac" --arg t "$type" \
          --argjson ia "$INACTIVITY_MS" '{site: $site, vlan: $vlan, ip: $ip, mac: $mac, sensorType: $t, inactivityTimeout: $ia}')"
  have="$(must GET "/api/plugins/telemetry/DEVICE/$id/values/attributes/SERVER_SCOPE?keys=site,vlan,ip,mac,sensorType,inactivityTimeout" \
          | jq 'map({(.key): .value}) | add // {}')"
  diff="$(jq -n --argjson w "$want" --argjson h "$have" '$w | with_entries(select(($h[.key] | tostring) != (.value | tostring)))')"
  if [[ "$diff" != "{}" ]]; then
    must POST "/api/plugins/telemetry/DEVICE/$id/attributes/SERVER_SCOPE" "$diff" >/dev/null
    say updated "attributes $name: $(jq -r 'keys | join(",")' <<<"$diff")"
  else
    say ok "attributes $name"
  fi
done

# ---- 3. site assets and "Contains" relations ---------------------------------------
echo "[assets]"
ap="$(must GET "/api/assetProfiles?pageSize=100&page=0&textSearch=site" | jq -r '.data[] | select(.name == "site") | .id.id' | head -1)"
if [[ -z "$ap" ]]; then
  ap="$(must POST /api/assetProfile '{"name":"site","description":"IoT lab site (Home, Factory, Farm). scripts/provision_tb.sh"}' | jq -r '.id.id')"
  say created "asset profile site"
else
  say ok "asset profile site"
fi
for site in $(printf '%s\n' "${ROWS[@]}" | awk '{print $2}' | awk '!seen[$0]++'); do
  api GET "/api/tenant/assets?assetName=$(urlenc "$site")"; asset="$BODY"
  if [[ "$HTTP" == 404 ]]; then
    asset="$(must POST /api/asset "$(jq -n --arg n "$site" --arg p "$ap" \
             '{name: $n, label: ($n + " site"), assetProfileId: {entityType: "ASSET_PROFILE", id: $p}}')")"
    say created "asset $site"
  else
    say ok "asset $site"
  fi
  aid="$(jq -r '.id.id' <<<"$asset")"
  for row in "${ROWS[@]}"; do
    read -r name s _ <<<"$row"; [[ "$s" == "$site" ]] || continue
    api GET "/api/relation?fromId=$aid&fromType=ASSET&relationType=Contains&toId=${DEVICE_ID[$name]}&toType=DEVICE"
    if [[ "$HTTP" == 404 ]]; then
      must POST /api/relation "$(jq -n --arg a "$aid" --arg d "${DEVICE_ID[$name]}" \
        '{from: {entityType: "ASSET", id: $a}, to: {entityType: "DEVICE", id: $d}, type: "Contains", typeGroup: "COMMON"}')" >/dev/null
      say created "relation $site Contains $name"
    else
      say ok "relation $site Contains $name"
    fi
  done
done

# ---- 4. tokens (git-ignored files, mode 600, never printed) -------------------------
echo "[tokens]"
for row in "${ROWS[@]}"; do
  read -r name _ <<<"$row"
  f="$TOKDIR/$name.token"
  creds="$(must GET "/api/device/${DEVICE_ID[$name]}/credentials")"
  if [[ "$(jq -r .credentialsType <<<"$creds")" == X509_CERTIFICATE ]]; then
    # Phase 6 x509 is on: the device logs in with its certificate; the token file is kept, so
    # security/x509.sh off can give the device the same token back
    [[ -s "$f" ]] || { echo "ERROR: $name uses X.509 and $f is missing" >&2; exit 1; }
    say ok "token $f (device uses its X.509 certificate now; token kept for x509 off)"; continue
  fi
  tok="$(jq -r 'select(.credentialsType == "ACCESS_TOKEN") | .credentialsId' <<<"$creds")"
  [[ -n "$tok" ]] || { echo "ERROR: $name has no access-token credentials" >&2; exit 1; }
  if [[ -f "$f" && "$(tr -d ' \r\n' < "$f")" == "$tok" ]]; then
    say ok "token $f"
  else
    # write in place (same inode), so a running container's bind mount sees the new content
    ( umask 077; printf '%s\n' "$tok" > "$f" ); chmod 600 "$f"
    say written "token $f"
  fi
done
unset tok creds

# ---- 5. dashboards ------------------------------------------------------------------
echo "[dashboards]"
for file in "$DASHDIR"/*.json; do
  [[ -f "$file" ]] || continue
  title="$(jq -r '.title' "$file")"
  sum="$(sha256sum "$file" | cut -c1-16)"
  desc="Built from $file (sha256 $sum) by scripts/provision_tb.sh. Edit the file in the repo, not here."
  id="$(must GET "/api/tenant/dashboards?pageSize=100&page=0&textSearch=$(urlenc "$title")" \
        | jq -r --arg t "$title" '.data[] | select(.title == $t) | .id.id' | head -1)"
  if [[ -z "$id" ]]; then
    must POST /api/dashboard "$(jq --arg d "$desc" '.configuration.description = $d' "$file")" >/dev/null
    say created "dashboard $title"
  else
    cur="$(must GET "/api/dashboard/$id")"
    if [[ "$(jq -r '.configuration.description // ""' <<<"$cur")" == "$desc" ]]; then
      say ok "dashboard $title"
    else
      # keeps assignedCustomers, so a rebuild does not undo security/tb-customers.sh
      must POST /api/dashboard "$(jq --arg d "$desc" --argjson cur "$cur" \
        '.configuration.description = $d | .id = $cur.id | .version = $cur.version
          | .assignedCustomers = $cur.assignedCustomers' "$file")" >/dev/null
      say updated "dashboard $title"
    fi
  fi
done

echo "Done: $CHANGES changes."
