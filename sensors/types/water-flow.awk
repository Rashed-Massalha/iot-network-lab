# farm-water-flow: 0 L/min, except 20-40 L/min while irrigation runs (6 of every 30 min).
function gen(   w) {
  w = walk(num("wf", 30), 30, 0.1, 1, 20, 40); S["wf"] = w
  J = "{" kv("waterFlow", irrigating() ? fmt(w, DEC["waterFlow"]) : 0) "}"
}
