#!/usr/bin/env bash
set +e
echo "==== verify $(date -Iseconds) ===="
ss -ltn | grep -E '8000|8011|8012|8014' || true
echo "HTTP:"
curl -sS --max-time 2 -o /dev/null -w 'face8000=%{http_code}\n' http://127.0.0.1:8000/TogetheROS/ || echo face8000=000
curl -sS --max-time 2 -o /dev/null -w 'mouth8011=%{http_code}\n' http://127.0.0.1:8011/ || echo mouth8011=000
curl -sS --max-time 2 -o /dev/null -w 'cup8012=%{http_code}\n' http://127.0.0.1:8012/ || echo cup8012=000
curl -sS --max-time 2 -o /dev/null -w 'ui8014=%{http_code}\n' http://127.0.0.1:8014/ || echo ui8014=000
echo "PIDFILES:"
echo "bridge=$(cat /tmp/gemini_bridge_960.pid 2>/dev/null) alive=$(kill -0 $(cat /tmp/gemini_bridge_960.pid 2>/dev/null) 2>/dev/null && echo y || echo n)"
echo "mouth=$(cat /tmp/mouth_open_alert.pid 2>/dev/null) alive=$(kill -0 $(cat /tmp/mouth_open_alert.pid 2>/dev/null) 2>/dev/null && echo y || echo n)"
echo "cup=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null) alive=$(kill -0 $(cat /tmp/cup_stereo_distance.pid 2>/dev/null) 2>/dev/null && echo y || echo n)"
echo "ui=$(cat /tmp/airbot_manual_ui.pid 2>/dev/null) alive=$(kill -0 $(cat /tmp/airbot_manual_ui.pid 2>/dev/null) 2>/dev/null && echo y || echo n)"
echo "PROCS:"
pgrep -af 'gemini_bridge_960.py|mouth_open_alert.py|cup_stereo_distance.py|airbot_manual_ui.py|face_landmarks_detection|mono2d_body_detection|camera_container' | grep -v pgrep | head -20
echo "CUP_LOG:"
grep -E 'ready|YOLO loaded|incompatible QoS|CUP_|idle|error' /tmp/cup_stereo_distance.log | tail -12
echo "BRIDGE:"
tail -4 /tmp/gemini_bridge_960.log
echo "MOUTH:"
curl -sS --max-time 2 http://127.0.0.1:8011/status | head -c 450; echo
echo "UI:"
curl -sS --max-time 2 http://127.0.0.1:8014/api/status | head -c 300; echo
CUP=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
if [ -n "$CUP" ] && [ -d "/proc/$CUP" ]; then
  echo "CUP_ENV:"
  tr '\0' '\n' < /proc/$CUP/environ | grep -E 'AIRBOT_GRASP_PUSH_M|AIRBOT_CAM_SX|AIRBOT_GRASP_Z_M|CUP_KEEP_YOLO' | sort
fi
echo "FACE_KNOBS:"
grep -E 'is_sync_mode|BPU tasks|bridge JPEG' /tmp/face_landmarks_gemini.log /tmp/face_start_now.log 2>/dev/null | tail -6
echo "==== verify done ===="
