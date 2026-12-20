#!/usr/bin/env bash
# mac-allowlist (switches): each sensor port accepts only its sensor's MAC address.
# Rules: configs/security/mac-allowlist/<switch>.nft
# Usage: security/mac-allowlist.sh on|off|status
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
nft_toggle mac-allowlist bridge "$SWITCHES" "$@"
