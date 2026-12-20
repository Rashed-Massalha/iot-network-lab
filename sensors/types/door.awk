# home-front-door / home-garage-door: mostly closed (0); opens about every 10 minutes
# on average and stays open 10-60 s.
function gen(   left) {
  left = num("left", 0) - dt
  if (left > 0) S["open"] = 1
  else { left = 0; S["open"] = 0; if (rand() < dt / 600) { left = 10 + rand() * 50; S["open"] = 1 } }
  S["left"] = left
  J = "{" kv("open", S["open"]) "}"
}
