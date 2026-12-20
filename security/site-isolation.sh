#!/usr/bin/env bash
# site-isolation (r-home, r-factory, r-farm): no traffic to or from other sites' sensors.
# Rules: configs/security/site-isolation.nft
# Usage: security/site-isolation.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
nft_toggle site-isolation inet "$SITE_ROUTERS" "$@"
