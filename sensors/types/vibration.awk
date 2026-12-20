# factory-vibration: 0.5-4.5 mm/s RMS around 2.
function gen() { S["vibration"] = walk(num("vibration", 2), 2, 0.02, 0.06, lo("vibration"), hi("vibration")); J = "{" kv("vibration", fmt(S["vibration"], DEC["vibration"])) "}" }
