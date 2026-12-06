#!/usr/bin/env bash
set +e
python3 /home/sunrise/_fix_crlf.py >/dev/null
pkill -f mono2d_body_detection || true
sleep 1
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
cd /home/sunrise/face_landmarks_run
MODEL_BODY=/opt/tros/humble/lib/mono2d_body_detection/config/multitask_body_head_face_hand_kps_960x544.hbm
# ensure local config copy
cp -f "$MODEL_BODY" ./config/ 2>/dev/null || true
ls -la config/
echo '=== run mono2d foreground 12s ==='
timeout 12 ros2 run mono2d_body_detection mono2d_body_detection --ros-args \
  --log-level info \
  -p is_shared_mem_sub:=0 \
  -p ros_img_topic_name:=/image_raw \
  -p ai_msg_pub_topic_name:=/hobot_mono2d_body_detection \
  -p model_file_name:=config/multitask_body_head_face_hand_kps_960x544.hbm \
  2>&1 | tee /tmp/mono2d_fg.log | tail -60
echo exit=$?
echo '=== info topic ==='
timeout 3 ros2 topic info /hobot_mono2d_body_detection || true
timeout 3 ros2 topic info /image_raw || true
