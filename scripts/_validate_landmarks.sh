#!/usr/bin/env bash
# person_body.jpg → mono2d → face landmarks (prove modelzoo end-to-end)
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
           'hobot_image_pub'
do
  for pid in $(pgrep -f "$pat" || true); do kill "$pid" 2>/dev/null || true; done
done
sleep 2
cd /home/sunrise/face_landmarks_run
MODEL_LM=/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm

nohup ros2 launch hobot_image_publisher hobot_image_publisher.launch.py \
  publish_message_topic_name:=/hbmem_img \
  publish_image_source:=config/person_body.jpg \
  publish_image_format:=jpg \
  publish_is_shared_mem:=True \
  publish_output_image_w:=960 \
  publish_output_image_h:=544 \
  publish_source_image_w:=960 \
  publish_source_image_h:=540 \
  publish_fps:=5 \
  >/tmp/fb_img.log 2>&1 &
sleep 2

# Also publish /image jpeg for websocket later
nohup ros2 launch hobot_image_publisher hobot_image_publisher.launch.py \
  publish_message_topic_name:=/image \
  publish_image_source:=config/person_body.jpg \
  publish_image_format:=jpg \
  publish_is_shared_mem:=False \
  publish_is_compressed_img_pub:=True \
  publish_output_image_w:=960 \
  publish_output_image_h:=544 \
  publish_fps:=5 \
  >/tmp/fb_jpg.log 2>&1 &
sleep 1

nohup ros2 run mono2d_body_detection mono2d_body_detection --ros-args \
  --log-level warn \
  -p is_shared_mem_sub:=1 \
  -p ai_msg_pub_topic_name:=/hobot_mono2d_body_detection \
  -p model_file_name:=config/multitask_body_head_face_hand_kps_960x544.hbm \
  -p model_type:=0 \
  >/tmp/fb_mono.log 2>&1 &
sleep 2

nohup ros2 run face_landmarks_detection face_landmarks_detection --ros-args \
  --log-level warn \
  -p is_shared_mem_sub:=1 \
  -p model_file_name:="$MODEL_LM" \
  -p ai_msg_pub_topic_name:=/hobot_face_landmarks_detection \
  -p ai_msg_sub_topic_name:=/hobot_mono2d_body_detection \
  >/tmp/fb_lmk.log 2>&1 &
sleep 6

echo '=== lmk log ==='
tail -20 /tmp/fb_lmk.log
echo '=== landmarks points ==='
timeout 12 python3 - <<'PY'
import rclpy
from ai_msgs.msg import PerceptionTargets
rclpy.init()
n = rclpy.create_node("lmk")
box = {"n": 0}
def cb(msg):
    box["n"] += 1
    print(f"msg#{box['n']} targets={len(msg.targets)}")
    for t in msg.targets:
        for r in t.rois:
            print(f"  roi {r.type} {r.rect.width}x{r.rect.height}")
        for p in t.points:
            print(f"  points {p.type} n={len(p.point)}")
    if box["n"] >= 2:
        raise SystemExit
n.create_subscription(PerceptionTargets, "/hobot_face_landmarks_detection", cb, 10)
try:
    rclpy.spin(n)
except SystemExit:
    pass
n.destroy_node(); rclpy.shutdown()
PY
