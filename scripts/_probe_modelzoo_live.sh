#!/usr/bin/env bash
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp

echo '=== cpu ==='
ps -eo pid,pcpu,pmem,comm,args --sort=-pcpu | head -15

echo '=== mono2d tail ==='
tail -15 /tmp/mono2d_body.log

echo '=== face tail ==='
tail -15 /tmp/face_landmarks_gemini.log

echo '=== topics ==='
timeout 3 ros2 topic list | grep -E 'hobot|hbmem|^/image$' || true

echo '=== mono2d once ==='
timeout 8 ros2 topic echo /hobot_mono2d_body_detection --once 2>&1 | head -100

echo '=== landmarks once ==='
timeout 8 ros2 topic echo /hobot_face_landmarks_detection --once 2>&1 | head -80

echo '=== hz image ==='
timeout 5 ros2 topic hz /image || true
