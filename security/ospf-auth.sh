#!/usr/bin/env bash
# ospf-auth (all 6 routers): OSPF packets carry an HMAC-SHA256 signature made with a shared
# key. On every router-to-router link, and also on the sensor VLAN interfaces: a rogue router
# would appear there, not on an ISP link. r-cloud eth3 is passive and needs none.
#
# The key is OSPF_AUTH_KEY in the git-ignored .env. It goes to vtysh through stdin (not the
# command line, where `ps` would show it) and is never saved to frr.conf. All routers are
# changed at the same moment: two neighbours must agree again within the 4 s dead interval.
# Usage: security/ospf-auth.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
MEASURE=ospf-auth
CHAIN=iot-ospf
case "${1:-}" in on|off|status) ;; *) echo "usage: security/ospf-auth.sh on|off|status" >&2; exit 2;; esac
need_lab $ALL_ROUTERS
ifs() { case $1 in r-home|r-farm) echo "eth1 $(vlan_ifs "$1")";; r-factory) echo "eth1 eth2 $(vlan_ifs "$1")";;
                   r-isp1|r-isp2) echo "eth1 eth2 eth3 eth4";; r-cloud) echo "eth1 eth2";; esac; }
is_on() {  # every interface uses the key chain
  local cfg; cfg="$(on_node "$1" vtysh -c "show running-config" | grep -c "ip ospf authentication key-chain $CHAIN")"
  [[ "$cfg" == "$(ifs "$1" | wc -w)" ]]; }
turn_on() {
  local i
  { printf "configure terminal\nkey chain %s\nkey 1\nkey-string %s\ncryptographic-algorithm hmac-sha-256\nexit\nexit\n" "$CHAIN" "$OSPF_AUTH_KEY"
    for i in $(ifs "$1"); do printf "interface %s\nip ospf authentication key-chain %s\nexit\n" "$i" "$CHAIN"; done
  } | docker exec -i "$(c "$1")" vtysh >/dev/null 2>&1
  is_on "$1"; }
turn_off() {
  local i
  { echo "configure terminal"
    for i in $(ifs "$1"); do printf "interface %s\nno ip ospf authentication key-chain %s\nno ip ospf authentication\nexit\n" "$i" "$CHAIN"; done
    echo "no key chain $CHAIN"
  } | docker exec -i "$(c "$1")" vtysh >/dev/null 2>&1
  ! on_node "$1" vtysh -c "show running-config" | grep -c "ip ospf authentication" >/dev/null; }
if [[ $1 == on ]]; then
  load_env
  [[ "${OSPF_AUTH_KEY:-}" =~ ^[A-Za-z0-9]{16,64}$ ]] || { echo "ERROR: OSPF_AUTH_KEY is missing in .env (16-64 letters/digits; make one with: openssl rand -hex 16)" >&2; exit 1; }
fi
run_toggle "$1" is_on turn_on turn_off $ALL_ROUTERS
