#!/usr/bin/env bash
# Resume Face stack after cup YOLO: bridge JPEG → codec → mono2d → landmarks.
set -euo pipefail
rm -f /tmp/face_bpu_pause.flag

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
export FACE_HBMEM_W=960
export FACE_HBMEM_H=544
export FACE_BRIDGE_FPS="${FACE_BRIDGE_FPS:-5}"
export FACE_JPEG_QUALITY="${FACE_JPEG_QUALITY:-45}"

RUN=/home/sunrise/face_landmarks_run
MODEL_LM=/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm
FACE_LOG=/tmp/face_landmarks_gemini.log
cd "$RUN"

# 1) Gemini → /image JPEG
if ! pgrep -f 'gemini_bridge_960.py' >/dev/null; then
  nohup python3 /home/sunrise/gemini_bridge_960.py >/tmp/gemini_bridge_960.log 2>&1 &
  echo $! >/tmp/gemini_bridge_960.pid
  echo "[resume_face] bridge started"
  sleep 1
fi

# 2) codec jpeg → hbmem
if ! pgrep -f 'hobot_codec_republish' >/dev/null; then
  nohup ros2 launch hobot_codec hobot_codec_decode.launch.py \
    codec_in_mode:=ros \
    codec_out_mode:=shared_mem \
    codec_in_format:=jpeg \
    codec_out_format:=nv12 \
    codec_sub_topic:=/image \
    codec_pub_topic:=/hbmem_img \
    codec_input_framerate:=5 \
    >>"$FACE_LOG" 2>&1 &
  echo "[resume_face] codec started"
  sleep 1
fi

# 3) mono2d watchdog
cat >/tmp/mono2d_watchdog.sh <<'WATCH'
#!/usr/bin/env bash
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
cd /home/sunrise/face_landmarks_run
while true; do
  if [[ -f /tmp/face_bpu_pause.flag ]]; then
    sleep 1
    continue
  fi
  echo "[mono2d] start $(date -Iseconds)" >>/tmp/mono2d_body.log
  ros2 run mono2d_body_detection mono2d_body_detection --ros-args \
    --log-level warn \
    -p is_shared_mem_sub:=1 \
    -p ai_msg_pub_topic_name:=/hobot_mono2d_body_detection \
    -p model_file_name:=config/multitask_body_head_face_hand_kps_960x544.hbm \
    -p model_type:=0 \
    -p image_gap:=1 \
    >>/tmp/mono2d_body.log 2>&1
  echo "[mono2d] exit=$? $(date -Iseconds)" >>/tmp/mono2d_body.log
  sleep 2
done
WATCH
sed -i 's/\r$//' /tmp/mono2d_watchdog.sh
chmod +x /tmp/mono2d_watchdog.sh

if ! pgrep -f 'mono2d_watchdog' >/dev/null; then
  nohup bash /tmp/mono2d_watchdog.sh >/dev/null 2>&1 &
  echo $! >/tmp/mono2d_watchdog.pid
fi
sleep 2

# 4) landmarks
if ! pgrep -f '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' >/dev/null; then
  nohup ros2 run face_landmarks_detection face_landmarks_detection --ros-args \
    --log-level warn \
    -p is_shared_mem_sub:=1 \
    -p model_file_name:="$MODEL_LM" \
    -p ai_msg_pub_topic_name:=/hobot_face_landmarks_detection \
    -p ai_msg_sub_topic_name:=/hobot_mono2d_body_detection \
    >>"$FACE_LOG" 2>&1 &
  echo $! >/tmp/face_landmarks_det.pid
fi
echo "[resume_face] bridge+codec+mono2d+landmarks requested"
