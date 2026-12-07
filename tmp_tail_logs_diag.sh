#!/bin/bash
set +e
echo "=== $(date -Iseconds) DIAG ==="
echo "--- procs ---"
pgrep -af 'cup_stereo_distance|mouth_open_alert|mono2d|face_landmarks|gemini_bridge' || true
echo "--- cup pid/env ---"
PID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
echo "cup_pid=$PID"
if [ -n "$PID" ] && [ -d "/proc/$PID" ]; then
  tr '\0' '\n' < "/proc/$PID/environ" | grep -E 'AIRBOT_GRASP_PUSH|AIRBOT_GRASP_RETREAT|AIRBOT_GRASP_PUSH_MAX|AIRBOT_HOME|AIRBOT_SERVO|AIRBOT_CART|AIRBOT_GRASP_SETTLE|AIRBOT_GRASP_STEP|AIRBOT_FOLLOW|AIRBOT_CAM' | sort
else
  echo "NO_CUP_PID"
  pgrep -af cup_stereo_distance || true
fi
echo "--- status ---"
python3 - <<'PY'
import json
try:
  print(json.dumps(json.load(open("/tmp/cup_seek_status.json")), indent=2)[:1200])
except Exception as e:
  print("status_err", e)
PY
echo "--- cup log tail ---"
tail -n 180 /tmp/cup_stereo_distance.log 2>/dev/null || echo NO_CUP_LOG
echo "--- mouth log tail ---"
tail -n 80 /tmp/mouth_open_alert.log 2>/dev/null || echo NO_MOUTH_LOG
echo "--- bridge / mono / landmarks ---"
for f in /tmp/gemini_bridge*.log /tmp/mono2d*.log /tmp/face_landmarks*.log /tmp/landmarks*.log /home/sunrise/face_landmarks_run/*.log; do
  [ -f "$f" ] || continue
  echo "=== $f ==="
  tail -n 40 "$f"
done
echo "--- grasp keywords in cup log ---"
grep -E 'grasp|ADVANCE|abort|lease|Traceback|ERROR|push_est|IDLE|phase|FOV|fail|crash|CLAMP|visual lost' /tmp/cup_stereo_distance.log 2>/dev/null | tail -n 120 || true
echo "=== DIAG DONE ==="
