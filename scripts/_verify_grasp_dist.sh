#!/bin/bash
set -e
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "PID=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_Z_M|AIRBOT_GRASP_PUSH_M|AIRBOT_GRASP_RETREAT_M|AIRBOT_GRASP_LIFT_M' | sort
echo ---
grep -E 'grasp_z=0\.25|push=0\.29|25cm' /tmp/cup_stereo_distance.log | tail -8
echo ---
ss -ltn | grep -E '8012|8014|8000' || true
echo ---
python3 - <<'PY'
import json
d=json.load(open("/tmp/cup_seek_status.json"))
print(d.get("phase"), d.get("message"))
PY
# Soft-restart mouth overlay only (keep :8014)
if [ -x /home/sunrise/start_mouth_open_alert.sh ]; then
  if [ -f /tmp/mouth_open_alert.pid ]; then kill "$(cat /tmp/mouth_open_alert.pid)" 2>/dev/null || true; fi
  pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
  sleep 1
  bash /home/sunrise/start_mouth_open_alert.sh || true
  sleep 1
fi
echo ---
pgrep -af 'cup_stereo_distance|mouth_open_alert|airbot_manual_ui' | grep -v bash || true
ss -ltn | grep -E '8012|8014|8000' || true
echo VERIFY_DONE