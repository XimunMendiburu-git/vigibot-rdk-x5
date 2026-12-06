#!/usr/bin/env bash
set -euo pipefail
PID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || echo "")
echo "pidfile=$PID"
if [[ -n "$PID" ]] && ps -p "$PID" >/dev/null 2>&1; then
  echo "cup: ALIVE"
  ps -p "$PID" -o pid,etime,cmd
else
  echo "cup: DEAD"
  pgrep -af 'cup_stereo_distance.py' | grep -v bash || true
fi
echo "=== status ==="
cat /tmp/cup_seek_status.json
echo
echo "=== ports ==="
ss -ltn | grep -E ':8012|:8013|:8011' || true
echo "=== airbot mode ==="
grep -E 'AIRBOT ready|connect failed|dry_run' /tmp/cup_stereo_distance.log | tail -8
echo "=== usb0 ==="
ip -br addr show usb0
pgrep -af 'mouth_approach_ptp' | grep -v bash || echo "ptp: down"
