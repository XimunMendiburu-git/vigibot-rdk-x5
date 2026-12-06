#!/usr/bin/env bash
# Restart Face Landmarks path with UDP FastDDS (matches fixed Orbbec). Keep orbbec up.
set +e
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/scripts:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
export AIRBOT_CAM_MODE=tcp AIRBOT_CAM_PRESET=gemini_wrist_v1
export AIRBOT_R_TCP_CAM="0,0,1,1,0,0,0,-1,0"
export AIRBOT_CAM_SX=-1.0 AIRBOT_CAM_SY=1.0 AIRBOT_CAM_SZ=1.0

# Ensure UDP profile exists
if [[ ! -f /tmp/fastdds_udp_orbbec.xml ]]; then
  echo "missing UDP profile"; exit 1
fi

echo "=== stop face + mouth + cup (KEEP orbbec) ==="
kill $(cat /tmp/cup_stereo_distance.pid 2>/dev/null) 2>/dev/null
kill $(cat /tmp/mouth_open_alert.pid 2>/dev/null) 2>/dev/null
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null
pkill -f 'gemini_bridge_960.py' 2>/dev/null
pkill -f 'body_det_face_landmarks' 2>/dev/null
pkill -f 'face_landmarks_detection' 2>/dev/null
pkill -f 'mono2d_body_detection' 2>/dev/null
pkill -f 'hobot_codec' 2>/dev/null
pkill -f 'ros2 launch face_landmarks' 2>/dev/null
pkill -f 'ros2 launch websocket' 2>/dev/null
pkill -f 'ros2 run mono2d_body' 2>/dev/null
pkill -f 'ros2 run face_landmarks' 2>/dev/null
fuser -k 8011/tcp 2>/dev/null
fuser -k 8012/tcp 2>/dev/null
# keep :8000/:8014 and orbbec
sleep 2

source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null

echo "=== orbbec still up? ==="
timeout 5 ros2 topic hz /camera/color/image_raw 2>&1 | head -6

RUN=/home/sunrise/face_landmarks_run
mkdir -p "$RUN/config"
cp -f /opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm "$RUN/config/" 2>/dev/null
cp -f /opt/tros/humble/lib/mono2d_body_detection/config/multitask_body_head_face_hand_kps_960x544.hbm "$RUN/config/" 2>/dev/null
cp -f /opt/tros/humble/lib/mono2d_body_detection/config/iou2*.json "$RUN/config/" 2>/dev/null

echo "=== bridge ==="
nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp \
  FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml \
  RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
  FACE_BRIDGE_FPS=5 FACE_JPEG_QUALITY=45 \
  FACE_COLOR_COMPRESSED=0 \
  python3 /home/sunrise/gemini_bridge_960.py >/tmp/gemini_bridge_960.log 2>&1 &
echo $! >/tmp/gemini_bridge_960.pid
sleep 2
tail -5 /tmp/gemini_bridge_960.log

FACE_CODEC_FPS="${FACE_CODEC_FPS:-30}"
echo "=== hobot_codec jpeg→hbmem input_framerate=${FACE_CODEC_FPS} ==="
cd "$RUN"
nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp \
  FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml \
  RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
  ros2 launch hobot_codec hobot_codec_decode.launch.py \
  codec_in_mode:=ros codec_out_mode:=shared_mem \
  codec_in_format:=jpeg codec_out_format:=nv12 \
  codec_sub_topic:=/image codec_pub_topic:=/hbmem_img \
  codec_input_framerate:="$FACE_CODEC_FPS" \
  >/tmp/face_codec.log 2>&1 &
echo $! >/tmp/hobot_codec_decode.pid
sleep 3

MODEL_LM=/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm
rm -f /tmp/face_bpu_pause.flag

FACE_IS_SYNC_MODE=1
echo "=== mono2d (sync=${FACE_IS_SYNC_MODE}, task_num=2) ==="
nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp \
  FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml \
  RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
  ros2 run mono2d_body_detection mono2d_body_detection --ros-args --log-level warn \
  -p is_shared_mem_sub:=1 \
  -p is_sync_mode:="$FACE_IS_SYNC_MODE" \
  -p dump_render_img:=0 \
  -p ai_msg_pub_topic_name:=/hobot_mono2d_body_detection \
  -p model_file_name:=config/multitask_body_head_face_hand_kps_960x544.hbm \
  -p model_type:=0 -p image_gap:=1 \
  >/tmp/mono2d_body.log 2>&1 &
echo $! >/tmp/mono2d_body.pid
sleep 4

echo "=== face landmarks (sync=${FACE_IS_SYNC_MODE}, task_num=4) ==="
nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp \
  FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml \
  RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
  ros2 run face_landmarks_detection face_landmarks_detection --ros-args --log-level warn \
  -p is_shared_mem_sub:=1 \
  -p is_sync_mode:="$FACE_IS_SYNC_MODE" \
  -p dump_render_img:=0 \
  -p model_file_name:="$MODEL_LM" \
  -p ai_msg_pub_topic_name:=/hobot_face_landmarks_detection \
  -p ai_msg_sub_topic_name:=/hobot_mono2d_body_detection \
  >/tmp/face_landmarks.log 2>&1 &
echo $! >/tmp/face_landmarks.pid
sleep 4

echo "=== websocket :8000 ==="
fuser -k 8000/tcp 2>/dev/null
sleep 1
nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp \
  FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml \
  RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
  ros2 launch websocket websocket.launch.py \
  websocket_image_topic:=/image \
  websocket_smart_topic:=/hobot_face_landmarks_detection \
  websocket_only_show_image:=False \
  websocket_output_fps:=0 \
  >/tmp/websocket.log 2>&1 &
sleep 3

echo "=== probe ==="
timeout 6 ros2 topic hz /image 2>&1 | head -8
timeout 6 ros2 topic hz /hobot_mono2d_body_detection 2>&1 | head -8
timeout 6 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -8
tail -10 /tmp/gemini_bridge_960.log
tail -10 /tmp/mono2d_body.log
tail -10 /tmp/face_landmarks.log

echo "=== restart mouth + cup + ensure UI ==="
export CUP_FORCE_DEMO=0 CUP_ALLOW_DEMO_FALLBACK=1 CUP_REQUIRE_MOUTH=1
export AIRBOT_FOLLOW_ONLY=0 AIRBOT_ENABLE=1 AIRBOT_FORCE_LIVE=1 AIRBOT_DRY_RUN=0
bash /home/sunrise/start_mouth_open_alert.sh
bash /home/sunrise/start_cup_seek.sh
sleep 2
# UI may already be up
if ! curl -s --max-time 1 http://127.0.0.1:8014/api/status >/dev/null; then
  bash /home/sunrise/start_airbot_manual_ui.sh
fi
sleep 2

echo "=== FINAL ==="
cat /tmp/cup_seek_status.json; echo
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
curl -s --max-time 2 http://127.0.0.1:8014/api/status > /tmp/_ui.json
python3 -c 'import json;s=json.load(open("/tmp/_ui.json")).get("status",{});print("UI",s.get("connected"),s.get("cam_extrinsic"),"tcp",s.get("tcp"))'
timeout 5 ros2 topic hz /camera/color/image_raw 2>&1 | head -5
ss -ltn | grep -E '8000|8011|8012|8014'
ip -br addr show usb0
rm -f /tmp/airbot_estop.flag /tmp/face_bpu_pause.flag
echo DONE
