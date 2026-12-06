#!/usr/bin/env bash
# Stop continuous cup YOLO (frees BPU) — wait for mouth again.
set +e
python3 /home/sunrise/_fix_crlf.py >/dev/null
pkill -f '/home/sunrise/cup_stereo_distance.py' || true
sleep 1
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export CUP_REQUIRE_MOUTH=1
export CUP_START_GEMINI_AT_BOOT=0
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo cup=$!
sleep 4
echo '=== fps check ==='
timeout 5 ros2 topic hz /camera/color/image_raw || true
timeout 5 ros2 topic hz /image_raw || true
timeout 5 ros2 topic hz /hobot_face_landmarks_detection || true
echo '=== status ==='
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
tail -5 /tmp/gemini_to_hbmem.log
tail -5 /tmp/yolo_face_roi.log
