#!/usr/bin/env bash
# Validate multitask modelzoo on person_body.jpg (no Gemini / no cup).
set -euo pipefail
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u

export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
CFG=/opt/tros/humble/lib/hobot_shm/config/shm_fastdds.xml
if [[ -f "$CFG" ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE="$CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  export ROS_DISABLE_LOANED_MESSAGES=0
fi

for pat in 'gemini_bridge_960' 'mono2d_watchdog' 'mono2d_body_detection' \
           'face_landmarks_detection' 'hobot_codec_republish' 'websocket' \
           'hobot_image_pub' 'cup_stereo_distance'
do
  for pid in $(pgrep -f "$pat" || true); do kill "$pid" 2>/dev/null || true; done
done
sleep 2

cd /home/sunrise/face_landmarks_run
cp -f /opt/tros/humble/lib/mono2d_body_detection/config/person_body.jpg ./config/ 2>/dev/null || true
cp -f /opt/tros/humble/lib/mono2d_body_detection/config/iou2*.json ./config/ 2>/dev/null || true
cp -f /opt/tros/humble/lib/mono2d_body_detection/config/multitask_body_head_face_hand_kps_960x544.hbm ./config/ 2>/dev/null || true

echo '[1] hobot_image_publisher → shared_mem /hbmem_img (person_body.jpg)'
nohup ros2 launch hobot_image_publisher hobot_image_publisher.launch.py \
  publish_message_topic_name:=/hbmem_img \
  publish_image_source:=config/person_body.jpg \
  publish_image_format:=jpg \
  publish_is_shared_mem:=True \
  publish_is_compressed_img_pub:=False \
  publish_output_image_w:=960 \
  publish_output_image_h:=544 \
  publish_source_image_w:=960 \
  publish_source_image_h:=540 \
  publish_fps:=5 \
  >/tmp/fb_img.log 2>&1 &
sleep 3

echo '[2] mono2d model_type=0'
nohup ros2 run mono2d_body_detection mono2d_body_detection --ros-args \
  --log-level warn \
  -p is_shared_mem_sub:=1 \
  -p ai_msg_pub_topic_name:=/hobot_mono2d_body_detection \
  -p model_file_name:=config/multitask_body_head_face_hand_kps_960x544.hbm \
  -p model_type:=0 \
  >/tmp/fb_mono.log 2>&1 &
sleep 6

echo '=== img log ==='
tail -15 /tmp/fb_img.log || true
echo '=== mono log ==='
tail -25 /tmp/fb_mono.log || true
echo '=== echo targets ==='
timeout 12 ros2 topic echo /hobot_mono2d_body_detection --once 2>&1 | head -160
