#!/usr/bin/env bash
# Demo 02, site-isolation: the hacked light at Home reaches a machine sensor in the Factory.
# Usage: demos/02-site-isolation.sh [--quiet]
. "$(dirname "$0")/lib.sh"
title "from a light bulb at home into the factory"
VIB=10.2.10.11
listener factory-vibration

say "All sites share one routed network. Without isolation, a hacked light at Home can reach the vibration sensor in the Factory."
need site-isolation=off
ping_from home-lights $VIB && pass "BEFORE: home-lights pings factory-vibration" || fail "BEFORE: ping does not work"
tcp_from home-lights $VIB 2222 && pass "BEFORE: home-lights opens a TCP connection to factory-vibration" || fail "BEFORE: TCP does not work"

say "With site isolation, r-home drops everything from its sensors to other sites (and r-factory drops it on arrival too)."
need site-isolation=on
ping_from home-lights $VIB && fail "AFTER: ping still works" || pass "AFTER: ping to factory-vibration is blocked"
tcp_from home-lights $VIB 2222 && fail "AFTER: TCP still works" || pass "AFTER: TCP to factory-vibration is blocked"
sensors_ok
