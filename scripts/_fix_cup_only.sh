#!/usr/bin/env bash
set +e
export HOME=/home/sunrise
LOG=/tmp/fix_cup_only.log
exec >"$LOG" 2>&1
echo "==== $(date -Iseconds) fix_cup_only ===="
CUPPID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
echo "old_cup=$CUPPID"
if [ -n "$CUPPID" ] && [ -d "/proc/$CUPPID" ]; then
  tr '\0' '\n' < /proc/$CUPPID/environ | grep -E 'AIRBOT_GRASP_PUSH|AIRBOT_CAM_SX|CUP_KEEP_YOLO' || true
fi
[ -n "$CUPPID" ] && kill -9 "$CUPPID" 2>/dev/null || true
pkill -9 -f cup_stereo_distance.py 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid
sleep 1
export AIRBOT_GRASP_Z_M=0.25
export AIRBOT_GRASP_PUSH_M=0.39
export AIRBOT_GRASP_RETREAT_M=0.39
export AIRBOT_GRASP_LIFT_M=0.05
export AIRBOT_CAM_SX=-1.0
export CUP_KEEP_YOLO_WARM=1
export CUP_PRELOAD_YOLO=1
bash /home/sunrise/start_cup_seek.sh
sleep 4
echo "NEW_PID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)"
ss -ltn | grep -E '8000|8011|8012|8014' || true
curl -sS --max-time 2 -o /dev/null -w 'face=%{http_code}\n' http://127.0.0.1:8000/TogetheROS/ || true
curl -sS --max-time 2 -o /dev/null -w 'mouth=%{http_code}\n' http://127.0.0.1:8011/ || true
curl -sS --max-time 2 -o /dev/null -w 'cup=%{http_code}\n' http://127.0.0.1:8012/ || true
curl -sS --max-time 2 -o /dev/null -w 'ui=%{http_code}\n' http://127.0.0.1:8014/ || true
echo "--- cup log ---"
tail -10 /tmp/cup_stereo_distance.log || true
echo "--- bridge ---"
tail -4 /tmp/gemini_bridge_960.log || true
echo "--- mouth ---"
curl -sS --max-time 2 http://127.0.0.1:8011/status || true
echo
echo "--- pids ---"
echo "bridge=$(cat /tmp/gemini_bridge_960.pid 2>/dev/null) mouth=$(cat /tmp/mouth_open_alert.pid 2>/dev/null) cup=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null) ui=$(cat /tmp/airbot_manual_ui.pid 2>/dev/null)"
pgrep -af 'gemini_bridge_960|mouth_open_alert|cup_stereo_distance|airbot_manual_ui|face_landmarks_detection' | grep -v pgrep || true
NEW=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
if [ -n "$NEW" ] && [ -d "/proc/$NEW" ]; then
  echo "--- cup env ---"
  tr '\0' '\n' < /proc/$NEW/environ | grep -E 'AIRBOT_GRASP_PUSH|AIRBOT_CAM_SX|CUP_KEEP_YOLO|AIRBOT_GRASP_Z' | sort
fi
echo "==== DONE ===="
