# home-lights: on/off switches about 4 times per hour (random start state); brightness
# 40-100 % while on, 0 while off.
function gen(   on, b) {
  on = num("on", rand() < 0.5 ? 1 : 0); if (rand() < dt / 900) on = 1 - on
  b = walk(num("bri", 70), 75, 0.05, 2, 40, 100)
  S["on"] = on; S["bri"] = b
  J = "{" kv("on", on) "," kv("brightness", on ? fmt(b, 0) : 0) "}"
}
