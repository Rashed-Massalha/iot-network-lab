# factory-pressure: 4-8 bar around 6.
function gen() { S["pressure"] = walk(num("pressure", 6), 6, 0.02, 0.03, lo("pressure"), hi("pressure")); J = "{" kv("pressure", fmt(S["pressure"], DEC["pressure"])) "}" }
