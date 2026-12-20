# farm-soil-ph: 5.8-7.2, very slow drift around 6.5.
function gen() { S["ph"] = walk(num("ph", 6.5), 6.5, 0.0005, 0.002, lo("ph"), hi("ph")); J = "{" kv("ph", fmt(S["ph"], DEC["ph"])) "}" }
