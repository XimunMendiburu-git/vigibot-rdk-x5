#!/usr/bin/env bash
set +e
pkill -f yolo_face_roi_pub.py || true
pkill -f face_landmarks_detection || true
pkill -f hobot_codec_republish || true
sleep 1
# reset bridge counter
pkill -f gemini_to_hbmem.py || true
sleep 1
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export FACE_BRIDGE_FPS=15
nohup python3 /home/sunrise/gemini_to_hbmem.py >/tmp/gemini_to_hbmem.log 2>&1 &
sleep 6
echo '=== gemini ==='
timeout 6 ros2 topic hz /camera/color/image_raw 2>&1 | tail -5
echo '=== raw ==='
timeout 6 ros2 topic hz /image_raw 2>&1 | tail -5
tail -4 /tmp/gemini_to_hbmem.log
# restore face stack
bash /home/sunrise/start_face_landmarks_gemini.sh >/tmp/face_restore.log 2>&1 &
echo restoring_face
