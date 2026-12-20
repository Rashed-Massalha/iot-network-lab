# farm-tank-level: drains slowly (faster while irrigating); when it falls below 25 % the
# pump refills it to 100 %.
function gen(   t, r) {
  t = num("tankLevel", 80); r = num("refill", 0)
  if (r) { t += 1.2; if (t >= 100) { t = 100; r = 0 } }
  else { t -= irrigating() ? 0.15 : 0.02; if (t < 25) r = 1 }
  S["tankLevel"] = clamp(t, lo("tankLevel"), hi("tankLevel")); S["refill"] = r
  J = "{" kv("tankLevel", fmt(S["tankLevel"], DEC["tankLevel"])) "}"
}
