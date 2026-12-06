#!/bin/bash
# Restore Face Landmarks video after stereo seek stole CSI.
set +e
echo "=== stop stereo seek / orphan camera ==="
pkill -9 -f 'stereonet_model|mipi_cam_dual|start_stereo_cup|/opt/tros/humble/lib/mipi_cam/mipi_cam' 2>/dev/null
pkill -9 -f 'body_det_face_landmarks|face_landmarks_detection|mono2d_body|hobot_codec|websocket' 2>/dev/null
pkill -f './sbin/nginx -p' 2>/dev/null
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null
rm -f /tmp/cup_seek_active.flag /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid \
  /tmp/cup_seek_status.json /tmp/face_landmarks_launch.pid
sleep 2

echo "=== restart face landmarks ==="
bash /home/sunrise/start_face_landmarks.sh
sleep 4

echo "=== restart mouth + cup (idle, no seek) ==="
export CUP_FORCE_DEMO=0
export CUP_ALLOW_DEMO_FALLBACK=1
bash /home/sunrise/start_mouth_open_alert.sh
# reinject overlay if needed
if [ -x /home/sunrise/inject_mouth_overlay.sh ]; then
  bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi
bash /home/sunrise/start_cup_seek.sh
sleep 3

echo "=== verify ==="
ss -ltn | grep -E ':8000|:8011|:8080' || true
pgrep -af 'mipi_cam|hobot_codec|websocket|face_landmarks|mouth_open|cup_stereo' | head -20
set +u
source /opt/tros/humble/setup.bash >/dev/null 2>&1
set -u
echo "--- hz /hbmem_img ---"
timeout 6 ros2 topic hz /hbmem_img 2>&1 | head -6
echo "--- hz /image ---"
timeout 6 ros2 topic hz /image 2>&1 | head -6
echo "--- topic info /image ---"
timeout 4 ros2 topic info /image 2>&1 | head -15
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
curl -sS -o /dev/null -w 'ui:%{http_code}\n' --max-time 2 http://127.0.0.1:8000/TogetheROS/
