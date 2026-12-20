# factory-flow: 50-150 L/min around 100.
function gen() { S["flow"] = walk(num("flow", 100), 100, 0.02, 1.2, lo("flow"), hi("flow")); J = "{" kv("flow", fmt(S["flow"], DEC["flow"])) "}" }
