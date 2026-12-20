# farm-wind-speed: 0-15 m/s; a slowly changing base wind plus short gusts that die away.
function gen(   b, g) {
  b = walk(num("base", 5), 5, 0.01, 0.15, 1, 10)
  g = num("gust", 0) * 0.6; if (rand() < 0.08) g += 2 + rand() * 4
  S["base"] = b; S["gust"] = g
  J = "{" kv("windSpeed", fmt(clamp(b + g, lo("windSpeed"), hi("windSpeed")), DEC["windSpeed"])) "}"
}
