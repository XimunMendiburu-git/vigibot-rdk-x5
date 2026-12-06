#!/bin/bash
set +e
sed -i 's/\r$//' /home/sunrise/cup_stereo_distance.py \
  /home/sunrise/mouth_open_alert.py \
  /home/sunrise/start_cup_seek.sh \
  /home/sunrise/inject_mouth_overlay.sh 2>/dev/null

# Stop cup/mouth only — keep Face Landmarks video if healthy
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null
# Kill any stereo seek that may have stolen CSI
if [ -f /tmp/cup_stereo_pipeline.pgid ] || pgrep -f 'stereonet_model|mipi_cam_dual' >/dev/null; then
  echo "stopping leftover stereo to restore face video"
  pkill -9 -f 'stereonet_model|start_stereo_cup|mipi_cam_dual' 2>/dev/null
  # If face mipi died, restart face stack
  if ! pgrep -f 'face_landmarks_detection' >/dev/null; then
    bash /home/sunrise/start_face_landmarks.sh
  fi
fi
rm -f /tmp/cup_seek_active.flag /tmp/cup_stereo_pipeline.lock \
  /tmp/cup_stereo_pipeline.pgid /tmp/cup_seek_status.json \
  /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid
sleep 1

# Ensure face landmarks still up
if ! pgrep -f 'face_landmarks_detection' >/dev/null; then
  echo "face landmarks missing — starting"
  bash /home/sunrise/start_face_landmarks.sh
  sleep 3
fi

export CUP_FORCE_DEMO=0
export CUP_ALLOW_DEMO_FALLBACK=0
bash /home/sunrise/start_mouth_open_alert.sh
bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
bash /home/sunrise/start_cup_seek.sh
sleep 3

echo "=== status ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
echo "=== ports ==="
ss -ltn | grep -E ':8000|:8011|:8012|:8080' || true
echo "=== procs ==="
pgrep -af 'mouth_open_alert|cup_stereo_distance|face_landmarks|mipi_cam|websocket' | head -15
echo "=== image hz ==="
set +u
source /opt/tros/humble/setup.bash >/dev/null 2>&1
set -u
timeout 5 ros2 topic hz /image 2>&1 | head -6
echo "YOLO MJPEG: http://BOARD:8012/"
echo "UI: http://BOARD:8000/TogetheROS/"
