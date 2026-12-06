#!/usr/bin/env bash
set +e
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
echo '=== gemini color ==='
timeout 5 ros2 topic hz /camera/color/image_raw || true
echo '=== image_raw ==='
timeout 5 ros2 topic hz /image_raw || true
echo '=== landmarks ==='
timeout 5 ros2 topic hz /hobot_face_landmarks_detection || true
echo '=== body ==='
timeout 5 ros2 topic hz /hobot_mono2d_body_detection || true
echo '=== mouth ==='
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
echo '=== yolo log ==='
tail -8 /tmp/yolo_face_roi.log
echo '=== bridge ==='
tail -6 /tmp/gemini_to_hbmem.log
