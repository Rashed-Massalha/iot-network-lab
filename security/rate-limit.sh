#!/usr/bin/env bash
# rate-limit (r-cloud): per sensor address, limits on new connections, open connections and
# packets toward ThingsBoard. Rules: configs/security/rate-limit.nft
#
# Also shortens how long r-cloud remembers a silent TCP connection (5 days -> 2 min).
# Connections that died in an outage would otherwise count against the limit of 3 for days.
# A live connection sends a keepalive every 30 s, so it is never forgotten.
# Usage: security/rate-limit.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
CT_EST=/proc/sys/net/netfilter/nf_conntrack_tcp_timeout_established
after_on()  { sh_node "$1" "echo 120 > $CT_EST"; }
after_off() { sh_node "$1" "echo 432000 > $CT_EST"; }
nft_toggle rate-limit inet r-cloud "$@"
