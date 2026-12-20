# farm-moisture: 15-45 %VWC. Dries slowly; rises while irrigation runs (6 of every 30 min,
# the same clock-based schedule as farm-water-flow and farm-tank-level).
function gen(   m) {
  m = num("moisture", 30)
  m += irrigating() ? 0.12 : -0.03
  m = walk(m, m, 0, 0.02, lo("moisture"), hi("moisture"))
  S["moisture"] = m
  J = "{" kv("moisture", fmt(m, DEC["moisture"])) "}"
}
