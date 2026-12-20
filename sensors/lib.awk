# Shared helpers for the sensor value generators (BusyBox awk; no bash in the sensors).
# Called by sensors/sensor.sh once per reading:
#   awk -v seed=N -v state="k=v;k=v" -v dev=<device> -v dt=<interval s> -v now=<epoch s> \
#       -v ranges=/sensors/ranges.conf -f lib.awk -f types/<type>.awk
# Prints one line: <new state>|<JSON message>. The state (random-walk positions etc.) is kept
# by sensor.sh in /tmp/sensor.state, so values continue smoothly across reconnects.
function clamp(x, l, h) { return x < l ? l : (x > h ? h : x) }
function gauss(   u, v) { u = rand(); v = rand(); if (u < 1e-12) u = 1e-12; return sqrt(-2 * log(u)) * cos(6.283185307 * v) }
function lo(k) { return RMIN[k] + 0 }
function hi(k) { return RMAX[k] + 0 }
# Mean-reverting random walk: pull toward target (theta), add noise (sigma), stay in [l, h].
function walk(x, target, theta, sigma, l, h) {
  x += theta * (target - x) + sigma * gauss()
  if (x < l) x = 2 * l - x
  if (x > h) x = 2 * h - x
  return clamp(x, l, h)
}
# Empty counts as missing: BusyBox awk creates S[k] (empty) BEFORE evaluating the right-hand
# side of "S[k] = walk(num(k, ...))", so (k in S) alone is not enough on the first reading.
function num(k, def) { return ((k in S) && S[k] != "") ? S[k] + 0 : def }
function fmt(v, d) { return sprintf("%." d "f", v) }
function kv(k, v) { return "\"" k "\":" v }
# Irrigation schedule shared by the farm sensors through the clock: 6 min of every 30 min.
function irrigating() { return (now % 1800) < 360 }
BEGIN {
  CONVFMT = "%.6f"
  srand(seed)
  n = split(state, pairs, ";")
  for (i = 1; i <= n; i++) if (split(pairs[i], p, "=") == 2) S[p[1]] = p[2]
  while ((getline line < ranges) > 0) {
    if (line ~ /^[ \t]*#/ || line ~ /^[ \t]*$/) continue
    split(line, f, /[ \t]+/)
    if (f[1] == dev) { RMIN[f[2]] = f[3]; RMAX[f[2]] = f[4]; DEC[f[2]] = f[5] }
  }
  close(ranges)
  gen()                                   # defined in types/<type>.awk: updates S[], sets J
  out = ""
  for (k in S) out = out (out == "" ? "" : ";") k "=" S[k]
  print out "|" J
}
