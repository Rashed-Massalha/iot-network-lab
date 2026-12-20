#!/usr/bin/env bash
# Demo 08, cloud-firewall: the ThingsBoard web UI from a sensor.
# Usage: demos/08-admin-ui.sh [--quiet]
. "$(dirname "$0")/lib.sh"
title "the admin web page from a light bulb"
ui_lab()  { attack home-lights curl -s -o /dev/null -m 4 -w '%{http_code}' "http://$TB_IP:8080/login"; }
VM_IP="$(ip -4 route get 1.1.1.1 | grep -oE 'src [0-9.]+' | cut -d' ' -f2)"
ui_host() { curl -s -o /dev/null -m 5 -w '%{http_code}' "http://$VM_IP:8080/login"; }

say "The web UI is for administrators. Without the firewall a hacked sensor can open the login page and guess passwords."
need cloud-firewall=off
a="$(ui_lab)"; h="$(ui_host)"; echo "home-lights -> $TB_IP:8080: HTTP $a;   host -> http://<VM_IP>:8080: HTTP $h" | show
[[ $a == 200 ]] && pass "BEFORE: the login page opens from home-lights" || fail "BEFORE: HTTP $a"
[[ $h == 200 ]] && pass "BEFORE: the login page opens from the host" || fail "BEFORE: host HTTP $h"

say "Port 8080 is not on the allow list of r-cloud. The administrators' way (host, Tailscale) does not pass r-cloud and keeps working."
need cloud-firewall=on
a="$(ui_lab)"; h="$(ui_host)"; echo "home-lights -> $TB_IP:8080: HTTP $a (000 = timeout);   host -> http://<VM_IP>:8080: HTTP $h" | show
[[ $a == 000 ]] && pass "AFTER: from home-lights the connection times out" || fail "AFTER: HTTP $a"
[[ $h == 200 ]] && pass "AFTER: from the host the page still opens" || fail "AFTER: host HTTP $h"
sensors_ok
