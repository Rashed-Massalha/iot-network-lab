# home-temperature: slow drift between 19 and 26 °C (set point wanders, reading follows it).
function gen(   k, t) {
  k = "temperature"
  t = walk(num("target", 22.5), 22.5, 0.002, 0.03, lo(k) + 1, hi(k) - 1)
  S["target"] = t
  S[k] = walk(num(k, t), t, 0.05, 0.04, lo(k), hi(k))
  J = "{" kv(k, fmt(S[k], DEC[k])) "}"
}
