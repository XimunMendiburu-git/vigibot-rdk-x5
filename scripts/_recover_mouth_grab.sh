#!/bin/bash
# Safe recover + soft-verify mouth→grab (no aggressive USB/network kills).
set -u
export HOME=/home/sunrise
cd /home/sunrise

echo "=== CONNECT / NET ==="
ip -br addr show usb0 || true
echo "PORTS:"
ss -ltn | awk '/:8000|:8011|:8012|:8014/ {print}'
echo

echo "=== PROCS ==="
pgrep -af cup_stereo_distance.py | grep -v 'pgrep\|bash -c' || echo 'cup: down'
pgrep -af mouth_open_alert.py | grep -v 'pgrep\|bash -c' || echo 'mouth: down'
pgrep -af gemini_bridge | grep -v 'pgrep\|bash -c' || echo 'gemini_bridge: down'
pgrep -af 'orbbec_camera|gemini_330' | grep -v 'pgrep\|bash -c' || echo 'orbbec: down'
pgrep -af airbot_manual_ui.py | grep -v 'pgrep\|bash -c' || echo 'manual_ui: down'
pgrep -af mouth_approach_ptp.py | grep -v 'pgrep\|bash -c' || echo 'mouth_tube: down'
echo

echo "=== CUP STATUS ==="
cat /tmp/cup_seek_status.json 2>/dev/null || echo NO_STATUS
echo
echo "=== MOUTH HTTP ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status || echo NO_8011
echo
echo "=== FACE HTTP ==="
curl -sS --max-time 2 -o /dev/null -w 'face:%{http_code}\n' http://127.0.0.1:8000/TogetheROS/ || echo face_fail
echo "=== CUP MJPEG ==="
curl -sS --max-time 2 -o /dev/null -w 'mjpeg:%{http_code}\n' http://127.0.0.1:8012/ || echo mjpeg_fail
echo

echo "=== CAMERA TOPIC (best effort) ==="
set +u
source /opt/ros/humble/setup.bash 2>/dev/null || true
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
timeout 4 ros2 topic hz /camera/color/image_raw 2>/dev/null || echo 'color_hz: unavailable'
echo

echo "=== ENV CUP (follow_only?) ==="
CPID=$(pgrep -n -f '/home/sunrise/cup_stereo_distance.py' || true)
if [ -n "${CPID:-}" ]; then
  tr '\0' '\n' < /proc/$CPID/environ | grep -E '^(AIRBOT_FOLLOW_ONLY|AIRBOT_ENABLE|AIRBOT_HOST|CUP_REQUIRE_MOUTH)=' | sort
else
  echo 'no cup pid'
fi
echo

echo "=== LOG SNIP ==="
grep -E 'ready|follow_only|mode=GRAB|AIRBOT ready|YOLO seek|arm lease|enter approach|enter grasp|grasp result|mouth_flag' /tmp/cup_stereo_distance.log 2>/dev/null | tail -35 || true
echo DONE_PROBE
