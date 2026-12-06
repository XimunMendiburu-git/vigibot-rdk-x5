#!/usr/bin/env bash
set +e
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1
cd /home/sunrise/face_landmarks_run
MODEL_LM=/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm

echo "=== current ==="
pgrep -af 'mono2d_body|face_landmarks|gemini_bridge|hobot_codec' | head -20
timeout 5 ros2 topic hz /hobot_mono2d_body_detection 2>&1 | head -6
timeout 5 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -6
timeout 4 ros2 topic hz /image 2>&1 | head -5

# Restart face landmarks if silent
if ! timeout 4 ros2 topic echo /hobot_face_landmarks_detection --once >/tmp/_lm1.out 2>&1; then
  echo "RESTART face landmarks + ensure single mono2d"
  pkill -f 'face_landmarks_detection' 2>/dev/null
  # if mono dead, restart
  if ! pgrep -f '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' >/dev/null; then
    nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
      ros2 run mono2d_body_detection mono2d_body_detection --ros-args --log-level warn \
      -p is_shared_mem_sub:=1 -p ai_msg_pub_topic_name:=/hobot_mono2d_body_detection \
      -p model_file_name:=config/multitask_body_head_face_hand_kps_960x544.hbm -p model_type:=0 -p image_gap:=1 \
      >/tmp/mono2d_body.log 2>&1 &
    echo mono=$!
    sleep 3
  fi
  nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
    ros2 run face_landmarks_detection face_landmarks_detection --ros-args --log-level warn \
    -p is_shared_mem_sub:=1 -p model_file_name:="$MODEL_LM" \
    -p ai_msg_pub_topic_name:=/hobot_face_landmarks_detection \
    -p ai_msg_sub_topic_name:=/hobot_mono2d_body_detection \
    >/tmp/face_landmarks.log 2>&1 &
  echo face=$!
  sleep 5
  timeout 6 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -8
  timeout 4 ros2 topic echo /hobot_face_landmarks_detection --once 2>&1 | head -30
  tail -15 /tmp/face_landmarks.log
else
  echo LANDMARKS_HAVE_MSG
  head -30 /tmp/_lm1.out
fi

curl -s --max-time 2 http://127.0.0.1:8011/status; echo
timeout 4 ros2 topic hz /camera/color/image_raw 2>&1 | head -4
ss -ltn | grep -E '8000|8011|8012|8014'
ip -br addr show usb0
echo DONE
