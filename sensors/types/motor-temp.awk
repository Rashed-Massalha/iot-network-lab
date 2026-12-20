# factory-motor-temp: 45-80 °C, load-dependent drift around ~62.
function gen(   t) {
  t = walk(num("target", 62), 62, 0.003, 0.1, 50, 75); S["target"] = t
  S["motorTemp"] = walk(num("motorTemp", t), t, 0.05, 0.15, lo("motorTemp"), hi("motorTemp"))
  J = "{" kv("motorTemp", fmt(S["motorTemp"], DEC["motorTemp"])) "}"
}
