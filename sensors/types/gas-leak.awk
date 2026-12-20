# factory-gas-leak: background 0-10 ppm around 2.5 (a leak would be far higher: inject only).
function gen() { S["gas"] = walk(num("gas", 2.5), 2.5, 0.05, 0.15, lo("gas"), hi("gas")); J = "{" kv("gas", fmt(S["gas"], DEC["gas"])) "}" }
