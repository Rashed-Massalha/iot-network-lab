#!/bin/sh
# Runs ulogd and keeps its log small (started by security/drop-logging.sh on).
# The firewall already limits each rule to 10 log lines/s; this limits the total size:
# at 5 MB the file moves to iot-drops.log.1 (replacing the older one), so at most ~10 MB.
LOG=/var/log/iot-drops.log
MAX=5000000
touch "$LOG"
ulogd -c /etc/ulogd-iot.conf &
PID=$!
trap 'kill "$PID" 2>/dev/null; exit 0' TERM INT
while kill -0 "$PID" 2>/dev/null; do
  if [ "$(stat -c %s "$LOG" 2>/dev/null || echo 0)" -gt "$MAX" ]; then
    mv "$LOG" "$LOG.1"; touch "$LOG"; kill -HUP "$PID"    # HUP: ulogd reopens the file
  fi
  sleep 10 & wait $!
done
