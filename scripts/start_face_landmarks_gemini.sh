#!/usr/bin/env bash
# Official modelzoo Face on Gemini (shared_mem path):
#   gemini_bridge_960.py  → /image JPEG 960x544 @~5fps
#   hobot_codec decode    → /hbmem_img
#   mono2d multitask.hbm  → face/body/hand ROI  (/hobot_mono2d_body_detection)
#   faceLandmark106pts    → /hobot_face_landmarks_detection
#   websocket             → :8000
set -euo pipefail

FACE_LOG=/tmp/face_landmarks_gemini.log
PIPE_LOG=/tmp/gemini_bridge_960.log
MONO_LOG=/tmp/mono2d_body.log
RUN=/home/sunrise/face_landmarks_run
MODEL_LM=/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm
MODEL_BODY=/opt/tros/humble/lib/mono2d_body_detection/config/multitask_body_head_face_hand_kps_960x544.hbm
SHM_CFG=/opt/tros/humble/lib/hobot_shm/config/shm_fastdds.xml

mkdir -p "$RUN/config"
cp -f "$MODEL_LM" "$RUN/config/" 2>/dev/null || true
cp -f "$MODEL_BODY" "$RUN/config/" 2>/dev/null || true
cp -f /opt/tros/humble/lib/mono2d_body_detection/config/iou2*.json "$RUN/config/" 2>/dev/null || true

kill_pat() {
  local pat="$1"
  for pid in $(pgrep -f "$pat" || true); do
    kill "$pid" 2>/dev/null || true
  done
}

for pat in \
  'body_det_face_landmarks' \
  'face_gemini_pipeline.py' \
  'gemini_bridge_960.py' \
  'gemini_to_hbmem.py' \
  'yolo_face_roi_pub.py' \
  'mono2d_watchdog' \
  'cup_stereo_distance.py' \
  '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' \
  '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' \
  '/opt/tros/humble/lib/websocket/websocket' \
  'hobot_codec_republish' \
  'hobot_image_pub' \
  'ros2 run face_landmarks_detection' \
  'ros2 run mono2d_body_detection' \
  'ros2 launch face_landmarks_detection' \
  'ros2 launch websocket' \
  'ros2 launch hobot_codec' \
  'ros2 launch hobot_image_publisher'
do
  kill_pat "$pat"
done
fuser -k 8000/tcp 2>/dev/null || true
for pid in $(pgrep -f './sbin/nginx -p' || true); do
  kill "$pid" 2>/dev/null || true
done
sleep 2

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u

export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
if [[ -f "$SHM_CFG" ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE="$SHM_CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  export ROS_DISABLE_LOANED_MESSAGES=0
fi
export FACE_HBMEM_W=960
export FACE_HBMEM_H=544
export FACE_BRIDGE_FPS="${FACE_BRIDGE_FPS:-5}"
export FACE_JPEG_QUALITY="${FACE_JPEG_QUALITY:-45}"

cd "$RUN"
rm -f "$FACE_LOG" "$PIPE_LOG" "$MONO_LOG"

echo "[face-gemini] bridge JPEG 960x544 @${FACE_BRIDGE_FPS}fps (modelzoo path, cup paused)"
nohup python3 /home/sunrise/gemini_bridge_960.py >"$PIPE_LOG" 2>&1 &
echo $! >/tmp/gemini_bridge_960.pid
echo $! >/tmp/face_gemini_pipeline.pid
sleep 2

echo "[face-gemini] hobot_codec jpeg→hbmem"
nohup ros2 launch hobot_codec hobot_codec_decode.launch.py \
  codec_in_mode:=ros \
  codec_out_mode:=shared_mem \
  codec_in_format:=jpeg \
  codec_out_format:=nv12 \
  codec_sub_topic:=/image \
  codec_pub_topic:=/hbmem_img \
  codec_input_framerate:=5 \
  >>"$FACE_LOG" 2>&1 &
echo $! >/tmp/hobot_codec_decode.pid
sleep 2

echo "[face-gemini] mono2d multitask (shared_mem)"
rm -f /tmp/face_bpu_pause.flag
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
  echo "[mono2d] exit=$? $(date -Iseconds) — restart in 2s" >>/tmp/mono2d_body.log
  sleep 2
done
WATCH
sed -i 's/\r$//' /tmp/mono2d_watchdog.sh
chmod +x /tmp/mono2d_watchdog.sh
nohup bash /tmp/mono2d_watchdog.sh >/dev/null 2>&1 &
echo $! >/tmp/mono2d_watchdog.pid
echo $! >/tmp/mono2d_body.pid
sleep 3

echo "[face-gemini] faceLandmark106pts"
nohup ros2 run face_landmarks_detection face_landmarks_detection --ros-args \
  --log-level warn \
  -p is_shared_mem_sub:=1 \
  -p model_file_name:="$MODEL_LM" \
  -p ai_msg_pub_topic_name:=/hobot_face_landmarks_detection \
  -p ai_msg_sub_topic_name:=/hobot_mono2d_body_detection \
  >>"$FACE_LOG" 2>&1 &
echo $! >/tmp/face_landmarks_det.pid
echo $! >/tmp/face_landmarks_launch.pid
sleep 1

echo "[face-gemini] websocket :8000"
nohup ros2 launch websocket websocket.launch.py \
  websocket_image_topic:=/image \
  websocket_smart_topic:=/hobot_face_landmarks_detection \
  websocket_only_show_image:=False \
  websocket_output_fps:=0 \
  >>"$FACE_LOG" 2>&1 &

# Mouth: sensitive + handoff (kill old so :8011 binds).
for pid in $(pgrep -f '/home/sunrise/[m]outh_open_alert.py' || true); do
  kill "$pid" 2>/dev/null || true
done
sleep 1
fuser -k 8011/tcp 2>/dev/null || true
export MOUTH_OPEN_THRESH="${MOUTH_OPEN_THRESH:-0.28}"
export MOUTH_CLOSE_THRESH="${MOUTH_CLOSE_THRESH:-0.16}"
export MOUTH_OPEN_CONFIRM_N="${MOUTH_OPEN_CONFIRM_N:-3}"
nohup python3 /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo $! >/tmp/mouth_open_alert.pid
if [[ -x /home/sunrise/inject_mouth_overlay.sh ]]; then
  bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi

# Cup sequential: idle until mouth handoff → pause face BPU → YOLO → depth.
for pid in $(pgrep -f '/home/sunrise/[c]up_stereo_distance.py' || true); do
  kill "$pid" 2>/dev/null || true
done
sleep 1
export CUP_REQUIRE_MOUTH=1
export CUP_START_GEMINI_AT_BOOT=0
export CUP_FREEZE_FACE=1
export CUP_MJPEG_MAX_FPS="${CUP_MJPEG_MAX_FPS:-8}"
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo $! >/tmp/cup_stereo_distance.pid
echo "[face-gemini] cup sequential (mouth→YOLO→depth, freeze face on seek)"

sleep 10
echo '=== procs ==='
ps -ef | grep -E 'gemini_bridge_960|mono2d_body|face_landmarks_detection|hobot_codec|mouth_open|websocket|nginx|mono2d_watch' | grep -v grep || true
echo '=== cpu top ==='
ps -eo pid,pcpu,comm,args --sort=-pcpu | head -8
echo '=== bridge ==='
tail -10 "$PIPE_LOG" || true
echo '=== mono2d ==='
tail -20 "$MONO_LOG" || true
echo '=== face ==='
tail -20 "$FACE_LOG" || true
echo '=== face rois sample ==='
timeout 8 python3 /home/sunrise/_echo_face_rois.py 2>&1 | head -40 || true
echo '=== landmarks sample ==='
timeout 8 ros2 topic echo /hobot_face_landmarks_detection --once 2>&1 | head -60 || true
echo '=== mouth ==='
curl -s --max-time 2 http://127.0.0.1:8011/status || true
echo
