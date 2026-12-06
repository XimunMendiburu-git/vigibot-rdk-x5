#!/usr/bin/env bash
set +e
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

echo "=== face procs ==="
pgrep -af 'face_landmarks|mono2d_body|hobot_codec' | head -20

echo "=== landmarks hz ==="
timeout 6 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -10

echo "=== /image hz ==="
timeout 5 ros2 topic hz /image 2>&1 | head -8

echo "=== body hz ==="
timeout 5 ros2 topic hz /hobot_mono2d_body_detection 2>&1 | head -8

echo "=== mouth ==="
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
echo "=== ports ==="
ss -ltn | grep -E '8000|8011|8012|8014'
