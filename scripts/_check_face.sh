#!/usr/bin/env bash
set +e
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null
CFG=/opt/tros/humble/lib/hobot_shm/config/shm_fastdds.xml
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE="$CFG"
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

echo "=== landmarks hz ==="
timeout 6 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -10
echo "=== body hz ==="
timeout 5 ros2 topic hz /hobot_mono2d_body_detection 2>&1 | head -8
echo "=== /image info ==="
timeout 5 ros2 topic hz /image 2>&1 | head -8
echo "=== color with shm profile ==="
timeout 6 ros2 topic hz /camera/color/image_raw 2>&1 | head -10
timeout 4 ros2 topic echo /camera/color/camera_info --once 2>&1 | head -25
echo "=== mouth log ==="
tail -15 /tmp/mouth_open_alert.log
echo "=== gemini bridge ==="
pgrep -af gemini_bridge | head -5
tail -10 /tmp/gemini_bridge*.log 2>/dev/null || ls /tmp/*gemini* 2>/dev/null | head
echo "=== UI quick ==="
curl -s --max-time 2 http://127.0.0.1:8014/api/status | python3 -c 'import sys,json;s=json.load(sys.stdin).get("status",{});print("connected",s.get("connected"),"armed",s.get("armed"),"estop",s.get("estop"),"tcp",s.get("tcp"),"cam",s.get("cam_extrinsic"))'
echo "=== cup ==="
cat /tmp/cup_seek_status.json; echo
