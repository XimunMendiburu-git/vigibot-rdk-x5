#!/usr/bin/env bash
set +e
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
ros2 topic list 2>/dev/null | grep -iE 'camera|color|image|compress' | head -40
echo '=== color hz ==='
timeout 4 ros2 topic hz /camera/color/image_raw 2>&1 | tail -8
echo '=== compressed? ==='
timeout 3 ros2 topic hz /camera/color/image_raw/compressed 2>&1 | tail -5
ps -ef | grep -E 'gemini_to|yolo_face|face_land|cup_stereo|orbbec|component' | grep -v grep
