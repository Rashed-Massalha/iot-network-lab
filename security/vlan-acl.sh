#!/usr/bin/env bash
# vlan-acl (r-home, r-factory, r-farm): no traffic between the VLANs of a site, and only
# source addresses of the own VLAN. Rules: configs/security/vlan-acl.nft
# Usage: security/vlan-acl.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
nft_toggle vlan-acl inet "$SITE_ROUTERS" "$@"
