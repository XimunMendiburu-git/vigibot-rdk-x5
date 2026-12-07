#!/usr/bin/env bash
set -euo pipefail
echo "==== verify_grasp_fast ===="
pgrep -af 'cup_stereo_distance|mouth_open_alert' || true
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "PIDFILE=$PID"
# Deduplicate cup if needed
mapfile -t cups < <(pgrep -f '/home/sunrise/cup_stereo_distance.py' || true)
for p in "${cups[@]}"; do
  if [ "$p" != "$PID" ]; then
    echo "KILL_STALE $p"
    kill -9 "$p" 2>/dev/null || true
  else
    echo "KEEP $p"
  fi
done
sleep 0.5
if ! kill -0 "$PID" 2>/dev/null; then
  echo "RESTART"
  bash /home/sunrise/start_cup_seek.sh
  sleep 4
  PID=$(cat /tmp/cup_stereo_distance.pid)
fi
echo "FINAL_PID=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_Z_TOL|AIRBOT_CENTER_FRAC|AIRBOT_CENTER_PX|AIRBOT_CENTER_CONFIRM|AIRBOT_GRASP_CONFIRM|AIRBOT_CENTER_GOOD|AIRBOT_GRASP_PUSH_M=' | sort
grep -E 'cup_stereo_distance ready|YOLO loaded|AIRBOT ready|ERROR|Traceback' /tmp/cup_stereo_distance.log | tail -20
pgrep -af 'cup_stereo_distance|mouth_open_alert' || true
echo "==== verify DONE ===="
