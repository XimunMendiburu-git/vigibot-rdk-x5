#!/bin/bash
set +e
echo "=== END of agent log ==="
tail -50 /tmp/agent_clean_restart.log
echo
echo "=== HTTP ==="
curl -sS --max-time 3 -o /dev/null -w 'face:%{http_code} ' http://127.0.0.1:8000/TogetheROS/
curl -sS --max-time 3 -o /dev/null -w 'mouth:%{http_code} ' http://127.0.0.1:8011/
curl -sS --max-time 3 -o /dev/null -w 'cup:%{http_code} ' http://127.0.0.1:8012/
curl -sS --max-time 3 -o /dev/null -w 'ui:%{http_code}\n' http://127.0.0.1:8014/
echo "=== usb0 ==="
ip -br addr show usb0
echo "=== cup env ==="
PID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
echo "cup_pid=$PID"
if [ -n "$PID" ] && [ -d "/proc/$PID" ]; then
  tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_Z_M|AIRBOT_GRASP_PUSH_M|AIRBOT_GRASP_RETREAT_M|AIRBOT_GRASP_LIFT_M|AIRBOT_CAM_SX|CUP_KEEP_YOLO|AIRBOT_APPROACH_GATE' | sort
fi
echo "=== mouth status ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status | head -c 500
echo
echo "=== procs ==="
pgrep -af 'mouth_open_alert|cup_stereo_distance|gemini_bridge_960|airbot_manual_ui|orbbec_camera|camera_container|face_landmarks_detection' | grep -v pgrep | head -15
echo "=== ss ==="
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
