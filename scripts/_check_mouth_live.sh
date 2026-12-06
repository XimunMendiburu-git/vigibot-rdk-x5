#!/usr/bin/env bash
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
echo "=== topic hz landmarks / depth ==="
timeout 4 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -6 || true
timeout 3 ros2 topic hz /camera/depth/image_raw 2>&1 | head -5 || true
echo "=== sample landmark msg types ==="
timeout 3 ros2 topic echo /hobot_face_landmarks_detection --once 2>&1 | head -40 || true
echo "=== approach after 8s ==="
sleep 8
curl -sS --max-time 2 http://127.0.0.1:8013/status; echo
tail -n 20 /tmp/mouth_approach_ptp.log || true
pgrep -af 'mouth_approach_ptp|mouth_open_alert|cup_stereo' | grep -v bash || true
ip -4 addr show usb0 | head -3