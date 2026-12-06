#!/bin/bash
set +e
echo "=== HTTP ==="
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 3 "http://127.0.0.1:$p/" 2>/dev/null)
  echo ":$p -> ${code:-fail}"
done
echo "=== BRIDGE STATUS ==="
curl -s --max-time 3 http://127.0.0.1:8000/status 2>/dev/null | head -c 800
echo
curl -s --max-time 3 http://127.0.0.1:8000/fps 2>/dev/null | head -c 400
echo
echo "=== 8011 STATUS ==="
curl -s --max-time 3 http://127.0.0.1:8011/status 2>/dev/null | head -c 800
echo
echo "=== 8012 STATUS ==="
curl -s --max-time 3 http://127.0.0.1:8012/status 2>/dev/null | head -c 1000
echo
echo "=== 8014 STATUS ==="
curl -s --max-time 3 http://127.0.0.1:8014/api/status 2>/dev/null | head -c 800
echo
echo "=== ENV SYNC MODE on live procs ==="
tr '\0' '\n' < /proc/619993/environ 2>/dev/null | grep -E 'FACE_|SYNC|FPS' || true
tr '\0' '\n' < /proc/619992/environ 2>/dev/null | grep -E 'FACE_|SYNC|FPS' || true
ps -o args= -p 619993 2>/dev/null
ps -o args= -p 619992 2>/dev/null
ps -o args= -p 619896 2>/dev/null
echo "=== LOG TAILS ==="
echo "--- bridge ---"
tail -50 /tmp/gemini_bridge_960.log
echo "--- face ---"
tail -50 /tmp/face_landmarks_gemini.log
echo "--- mono2d ---"
tail -40 /tmp/mono2d_body.log
echo "--- mouth ---"
tail -40 /tmp/mouth_open_alert.log
echo "--- cup ---"
tail -50 /tmp/cup_stereo_distance.log
echo "--- cup pipe ---"
tail -40 /tmp/cup_stereo_pipeline.log
echo "--- ui ---"
tail -50 /tmp/airbot_manual_ui.log
echo "--- ui restart ---"
tail -80 /tmp/ui_restart_pipeline.log
echo "=== ROS TOPICS SAMPLE ==="
source /opt/ros/humble/setup.bash >/dev/null 2>&1
source /opt/tros/humble/setup.bash >/dev/null 2>&1
timeout 3 ros2 topic hz /hobot_mono2d_body_detection 2>&1 | head -5
timeout 3 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -5
timeout 2 ros2 topic echo /hobot_mono2d_body_detection --once 2>&1 | head -40
echo "=== DMESG RECENT ==="
dmesg -T 2>/dev/null | tail -40
echo "=== LOAD ==="
uptime
ps aux --sort=-%cpu | head -15
