#!/usr/bin/env bash
# cloud-firewall (r-cloud): default deny; only MQTT (1883, 8883) and ping to ThingsBoard.
# Rules: configs/security/cloud-firewall.nft
# Usage: security/cloud-firewall.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
nft_toggle cloud-firewall inet r-cloud "$@"
