# home-power-meter: power 200-3000 W (base load + appliances switching on and off);
# energy in kWh only ever increases. On a fresh container it starts from the energy the
# 3 kW maximum would have used since 2026-01-01, which is always at least as much as any
# earlier run could have counted, so the meter never goes backwards after a redeploy.
function gen(   p, e) {
  p = num("power", 600)
  if (rand() < dt / 300) p += (rand() < 0.5 ? -1 : 1) * (300 + rand() * 700)
  p = walk(clamp(p, lo("power"), hi("power")), 700, 0.01, 25, lo("power"), hi("power"))
  e = ("energy" in S) ? S["energy"] + p * dt / 3600000 : (now - 1767225600) / 3600 * 3.0
  S["power"] = p; S["energy"] = e
  J = "{" kv("power", fmt(p, 0)) "," kv("energy", fmt(e, DEC["energy"])) "}"
}
