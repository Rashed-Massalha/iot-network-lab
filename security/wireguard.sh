#!/usr/bin/env bash
# wireguard (Phase 6): one WireGuard tunnel from each site router to r-cloud (r-cloud: 3 peers).
# Tunnel endpoints are the router loopbacks (10.255.0.x): the encrypted packets (UDP 51820)
# follow OSPF across the ISPs, so a tunnel survives an ISP link failure by itself.
#
# Inside the tunnels: only traffic between the site VLAN subnets and 10.100.0.0/24. This is done
# with policy routing: rules with priority 100 send exactly that traffic to routing table 200,
# which holds static routes through wg0. The rules are checked before the normal table, so they
# win over every OSPF route (even a more specific one, e.g. a rogue router's /32), and nothing is
# announced into OSPF. OSPF, the loopbacks and router-to-router traffic stay outside.
#   site router: from <its 3 VLAN subnets>          -> table 200: 10.100.0.0/24 dev wg0
#   r-cloud:     from 10.100.0.0/24, from 10.254.0.0/24 -> table 200: the 9 VLAN subnets dev wg0
#                iif wg0 (what leaves the tunnels)   -> table 200: 10.100.0.0/24 dev eth3
# Tunnel addresses 10.254.0.0/24 (r-cloud .1, r-home .2, r-factory .3, r-farm .4), tunnel MTU
# 1420 (see docs/design.md).
#
# Keys: secrets/wireguard/<router>.key (git-ignored, mode 600), made on first use, given to the
# routers at runtime through stdin; never printed. Public keys: <router>.pub next to them.
# Firewall: configs/security/wireguard.nft (UDP 51820 only between the loopbacks).
# Usage: security/wireguard.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
MEASURE=wireguard FAMILY=inet TABLE=iot_wireguard
case "${1:-}" in on|off|status) ;; *) echo "usage: security/wireguard.sh on|off|status" >&2; exit 2;; esac
need_lab $FW_ROUTERS
KEYS=secrets/wireguard PORT=51820 MTU=1420 RT=200 PREF=100
declare -A LO=([r-home]=10.255.0.1 [r-factory]=10.255.0.2 [r-farm]=10.255.0.3 [r-cloud]=10.255.0.21)
declare -A TUN=([r-cloud]=10.254.0.1 [r-home]=10.254.0.2 [r-factory]=10.254.0.3 [r-farm]=10.254.0.4)
declare -A NETS=([r-home]="10.1.10.0/24 10.1.20.0/24 10.1.30.0/24" [r-factory]="10.2.10.0/24 10.2.20.0/24 10.2.30.0/24"
                 [r-farm]="10.3.10.0/24 10.3.20.0/24 10.3.30.0/24")
CLOUD_NET=10.100.0.0/24 TUN_NET=10.254.0.0/24 ICMP_IN=/proc/sys/net/ipv4/icmp_errors_use_inbound_ifaddr

keys() {  # create missing key pairs (inside a router container: it has wg)
  git check-ignore -q "$KEYS/x.key" || { echo "ERROR: $KEYS is not git-ignored; refusing to create keys" >&2; exit 1; }
  mkdir -p "$KEYS"; chmod 700 "$KEYS"
  local r; for r in $FW_ROUTERS; do
    [[ -s $KEYS/$r.key ]] || ( umask 077; on_node r-cloud wg genkey > "$KEYS/$r.key" )
    [[ -s $KEYS/$r.pub ]] || docker exec -i "$(c r-cloud)" wg pubkey < "$KEYS/$r.key" > "$KEYS/$r.pub"
  done
}
peers_of() { [[ $1 == r-cloud ]] && echo "$SITE_ROUTERS" || echo r-cloud; }
allowed_of() {  # what may come out of the tunnel from peer $1 (and is sent to it)
  if [[ $1 == r-cloud ]]; then echo "$CLOUD_NET,${TUN[r-cloud]}/32"
  else echo "$(tr ' ' ',' <<<"${NETS[$1]}"),${TUN[$1]}/32"; fi
}
# policy routing: the rules (one per line) and the routes of table 200 (one per line)
rules_of() {
  if [[ $1 == r-cloud ]]; then printf 'from %s\n' $CLOUD_NET $TUN_NET; echo "iif wg0"
  else printf 'from %s\n' ${NETS[$1]}; fi
}
routes_of() {
  if [[ $1 == r-cloud ]]; then printf '%s dev wg0\n' ${NETS[r-home]} ${NETS[r-factory]} ${NETS[r-farm]}; echo "$CLOUD_NET dev eth3"
  else echo "$CLOUD_NET dev wg0"; fi
}
# zebra: the encrypted packets leave with the loopback as source address (route-map on the
# OSPF routes to the peer loopbacks)
frr_src() {  # ROUTER [no]
  local r=$1 p seq=5
  { echo "configure terminal"
    if [[ -z "${2:-}" ]]; then
      for p in $(peers_of "$r"); do echo "ip prefix-list WG-PEERS seq $seq permit ${LO[$p]}/32"; seq=$((seq + 5)); done
      printf 'route-map WG-SRC permit 10\n match ip address prefix-list WG-PEERS\n set src %s\nexit\nroute-map WG-SRC permit 20\nexit\nip protocol ospf route-map WG-SRC\n' "${LO[$r]}"
    else
      printf 'no ip protocol ospf route-map WG-SRC\nno route-map WG-SRC\nno ip prefix-list WG-PEERS\n'
    fi; } | docker exec -i "$(c "$r")" vtysh >/dev/null
}

is_on() {
  local r=$1
  sh_node "$r" "ip link show wg0 >/dev/null 2>&1 && [ \"\$(wg show wg0 peers | wc -l)\" = $(wc -w <<<"$(peers_of "$r")") ] \
                && ip rule show pref $PREF | grep -q 'lookup $RT' && ip route show table $RT | grep -q wg0" 2>/dev/null \
    && [[ -z "$(on_node "$r" wg show wg0 endpoints | awk '$2 !~ /^10\.255\.0\.[0-9]+:51820$/')" ]] \
    && nft_is_on "$r" \
    && on_node "$r" vtysh -c 'show running-config' | grep -c 'ip protocol ospf route-map WG-SRC' >/dev/null
}
turn_on() {
  # Order matters: the loopback source address (zebra) and the firewall come BEFORE the tunnel.
  # WireGuard "roams": it adopts the source address of every valid packet as the peer's new
  # endpoint. A first handshake sent from an interface address would be learned as endpoint
  # and then dropped by the loopback-only firewall rule (Phase 6 finding).
  local r=$1 p
  frr_src "$r" || return 1
  ! nft_is_on "$r" || nft_off "$r"
  nft_on "$r" || return 1  # firewall table, log rules if drop-logging is on, conntrack -F
  docker exec -i "$(c "$r")" sh -c "ip link del wg0 2>/dev/null; ip link add wg0 type wireguard && wg set wg0 listen-port $PORT private-key /dev/stdin" < "$KEYS/$r.key" || return 1
  # ICMP errors (e.g. traceroute's "time exceeded") from the address of the interface the packet
  # came in on: for tunnel traffic that is wg0, so the answer also goes back through the tunnel
  sh_node "$r" "ip addr replace ${TUN[$r]}/24 dev wg0 && ip link set wg0 mtu $MTU up && echo 1 > $ICMP_IN" || return 1
  { echo "ip route flush table $RT 2>/dev/null; while ip rule del pref $PREF 2>/dev/null; do :; done"
    routes_of "$r" | sed "s/^/ip route replace /; s/\$/ table $RT || exit 1/"
    rules_of "$r"  | sed "s/^/ip rule add pref $PREF /; s/\$/ lookup $RT || exit 1/"; } | docker exec -i "$(c "$r")" sh || return 1
  for p in $(peers_of "$r"); do
    on_node "$r" wg set wg0 peer "$(cat "$KEYS/$p.pub")" endpoint "${LO[$p]}:$PORT" allowed-ips "$(allowed_of "$p")" persistent-keepalive 25 || return 1
  done
}
turn_off() {
  local r=$1
  sh_node "$r" "while ip rule del pref $PREF 2>/dev/null; do :; done; ip route flush table $RT 2>/dev/null; ip link del wg0 2>/dev/null; echo 0 > $ICMP_IN; true"
  frr_src "$r" no
  ! nft_is_on "$r" || nft_off "$r"
}
# For "off", any trace of the tunnel counts as on, so that "off" always cleans up completely.
has_any() {
  sh_node "$1" "ip link show wg0 >/dev/null 2>&1 || ip rule show pref $PREF | grep -q . || ip route show table $RT 2>/dev/null | grep -q ." 2>/dev/null \
    || nft_is_on "$1" || on_node "$1" vtysh -c 'show running-config' | grep -c 'WG-SRC' >/dev/null
}
[[ $1 == on ]] && keys
if [[ $1 == off ]]; then run_toggle off has_any turn_on turn_off $FW_ROUTERS
else run_toggle "$1" is_on turn_on turn_off $FW_ROUTERS; fi
