#!/usr/bin/env bash
set +e
python3 /home/sunrise/_fix_crlf.py >/dev/null 2>&1
for pid in $(pgrep -f '/home/sunrise/[f]ace_gemini_pipeline.py' || true); do
  kill "$pid" 2>/dev/null || true
done
sleep 1
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export CUP_PYDEV_ROOT=/app/pydev_demo
export FACE_BRIDGE_FPS=10
export FACE_YOLO_HZ=5
export FACE_ROI_MAX=128
export FACE_ROI_MIN=72
export FACE_YOLO_SCORE=0.25
nohup python3 /home/sunrise/face_gemini_pipeline.py >/tmp/face_gemini_pipeline.log 2>&1 &
echo pipe=$!
sleep 7
echo '=== pipe ==='
tail -12 /tmp/face_gemini_pipeline.log
echo '=== kps once ==='
timeout 6 ros2 topic echo /hobot_face_landmarks_detection --once 2>&1 | head -70
echo '=== mouth ==='
curl -s --max-time 2 http://127.0.0.1:8011/status || true
echo
