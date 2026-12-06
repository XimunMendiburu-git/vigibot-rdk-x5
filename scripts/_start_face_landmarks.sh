#!/bin/bash
# Start TROS Face Landmarks + websocket UI (port 8000 via nginx in webservice).
set +e
cd /home/sunrise/face_landmarks_run || mkdir -p /home/sunrise/face_landmarks_run && cd /home/sunrise/face_landmarks_run

# Copy model config if missing
if [ ! -f config/faceLandmark106pts.hbm ]; then
  mkdir -p config
  cp -n /opt/tros/humble/share/face_landmarks_detection/config/* config/ 2>/dev/null
fi

pkill -f 'body_det_face_landmarks|face_landmarks_det|mono2d_body|hobot_face' 2>/dev/null
pkill -f './sbin/nginx -p' 2>/dev/null
# Free CSI from stereo seek leftovers
pkill -9 -f 'stereonet_model|mipi_cam|start_stereo_cup' 2>/dev/null
rm -f /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid /tmp/cup_seek_active.flag
sleep 1

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u

export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
LOG=/tmp/face_landmarks_launch.log
rm -f "$LOG"

# Prefer dual-friendly defaults; launch picks mipi if present
nohup ros2 launch face_landmarks_detection body_det_face_landmarks_det.launch.py \
  mipi_image_width:=960 mipi_image_height:=544 mipi_image_framerate:=30.0 \
  >"$LOG" 2>&1 &
echo $! > /tmp/face_landmarks_launch.pid
echo "started face_landmarks pid=$(cat /tmp/face_landmarks_launch.pid) log=$LOG"
sleep 8
echo "=== log tail ==="
tail -n 60 "$LOG"
echo "=== procs ==="
pgrep -af 'mipi_cam|face_landmarks|nginx|mono2d|hobot_dnn' | head -30 || true
echo "=== ports ==="
ss -ltn | grep -E ':8000|:8011' || true
echo "=== topic ==="
timeout 8 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -10 || true
echo "=== status ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status || true
echo
