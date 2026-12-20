# factory-smoke: smoke 0 (no alarm); obscuration stays under 1 %/m (normal dust ~0.2).
function gen() {
  S["obsc"] = walk(num("obsc", 0.2), 0.2, 0.05, 0.01, 0, hi("obscuration") * 0.95)
  J = "{" kv("smoke", 0) "," kv("obscuration", fmt(S["obsc"], DEC["obscuration"])) "}"
}
