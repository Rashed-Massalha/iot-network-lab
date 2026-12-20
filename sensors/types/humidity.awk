# home-humidity (35-60 %RH) and farm-humidity (30-90 %RH): same type, range from ranges.conf.
function gen(   k, mid, span) {
  k = "humidity"; mid = (lo(k) + hi(k)) / 2; span = hi(k) - lo(k)
  S[k] = walk(num(k, mid), mid, 0.005, span / 120, lo(k), hi(k))
  J = "{" kv(k, fmt(S[k], DEC[k])) "}"
}
