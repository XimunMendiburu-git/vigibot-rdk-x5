#!/usr/bin/env bash
# Official modelzoo Face on Gemini (shared_mem path):
#   gemini_bridge_960.py  → /image JPEG 960x544 @~12fps (worker encode)
#   hobot_codec decode    → /hbmem_img
#   mono2d multitask.hbm  → face/body/hand ROI  (/hobot_mono2d_body_detection)
#                           TROS hardcodes task_num=2 (dual BPU task threads)
#   faceLandmark106pts    → /hobot_face_landmarks_detection (task_num=4)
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

# Hard-kill previous face/codec/websocket consumers (SIGKILL). Do NOT kill
# orbbec/camera_container here — Relancer / cup owns Gemini USB lifecycle.
# NEVER launch MIPI (start_face_landmarks.sh / mipi_cam).
kill_pat() {
  local pat="$1"
  for pid in $(pgrep -f "$pat" || true); do
    kill -9 "$pid" 2>/dev/null || true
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
  '/home/sunrise/mouth_open_alert.py' \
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
  'ros2 launch hobot_image_publisher' \
  '/opt/tros/humble/lib/mipi_cam/mipi_cam' \
  'mipi_cam_dual' \
  'stereonet_model_node' \
  'start_stereo_cup_pipeline' \
  'body_det_face_landmarks_det.launch.py' \
  'ffmpeg.*video[0-9]' \
  'vigi-encode-gemini'
do
  kill_pat "$pat"
done
fuser -k 8000/tcp 8011/tcp 2>/dev/null || true
for pid in $(pgrep -f './sbin/nginx -p' || true); do
  kill -9 "$pid" 2>/dev/null || true
done
sleep 2
# Verify hard-kill took (second pass if needed)
for pat in gemini_bridge_960 face_landmarks_detection mono2d_body_detection hobot_codec_republish mipi_cam; do
  for pid in $(pgrep -f "$pat" || true); do
    kill -9 "$pid" 2>/dev/null || true
  done
done
sleep 1

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u

export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
# Prefer Orbbec UDP profile when Relancer left it; else TROS SHM for codec↔mono2d.
UDP_CFG="${FASTRTPS_DEFAULT_PROFILES_FILE:-/tmp/fastdds_udp_orbbec.xml}"
if [[ -f "$UDP_CFG" ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE="$UDP_CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
elif [[ -f "$SHM_CFG" ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE="$SHM_CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  export ROS_DISABLE_LOANED_MESSAGES=0
fi
export FACE_HBMEM_W=960
export FACE_HBMEM_H=544
# Encode worker + RELIABLE depth=8 keep spin free; stay at 5fps so landmarks can
# match hbmem stamps (10fps + ~200ms delay → perpetual "frame find ai ts fail").
# RAW color: compressed→re-JPEG path dropped multitask face ROIs (body-only).
# HARD-PIN (ignore inherited env): FPS experiments / _relancer_stack_now used to
# poison Relancer children with sync=0 compressed=1 → whole face stack dead.
export FACE_BRIDGE_FPS=5
export FACE_JPEG_QUALITY=45
export FACE_CODEC_FPS="${FACE_CODEC_FPS:-30}"
export FACE_COLOR_COMPRESSED=0
# X5: 1 physical BPU core; TROS mono2d task_num=2 / landmarks task_num=4 (hardcoded).
# MUST stay sync (is_sync_mode=1): async breaks landmarks shared_mem matching
# ("frame find ai ts … fail" → empty kps / perpetual bad landmarks).
export FACE_IS_SYNC_MODE=1
export FACE_DUMP_RENDER="${FACE_DUMP_RENDER:-0}"
export CUP_BPU_CORES="${CUP_BPU_CORES:-0,1}"

cd "$RUN"
rm -f "$FACE_LOG" "$PIPE_LOG" "$MONO_LOG"

echo "[face-gemini] bridge JPEG 960x544 @${FACE_BRIDGE_FPS}fps compressed=${FACE_COLOR_COMPRESSED} (BPU sync=${FACE_IS_SYNC_MODE})"
nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp \
  FASTRTPS_DEFAULT_PROFILES_FILE="${FASTRTPS_DEFAULT_PROFILES_FILE:-}" \
  RMW_FASTRTPS_USE_QOS_FROM_XML="${RMW_FASTRTPS_USE_QOS_FROM_XML:-0}" \
  FACE_BRIDGE_FPS="$FACE_BRIDGE_FPS" FACE_JPEG_QUALITY="$FACE_JPEG_QUALITY" \
  FACE_COLOR_COMPRESSED="$FACE_COLOR_COMPRESSED" \
  FACE_HBMEM_W="$FACE_HBMEM_W" FACE_HBMEM_H="$FACE_HBMEM_H" \
  python3 /home/sunrise/gemini_bridge_960.py >"$PIPE_LOG" 2>&1 &
echo $! >/tmp/gemini_bridge_960.pid
echo $! >/tmp/face_gemini_pipeline.pid
sleep 2

echo "[face-gemini] hobot_codec jpeg→hbmem @${FACE_CODEC_FPS}fps"
nohup ros2 launch hobot_codec hobot_codec_decode.launch.py \
  codec_in_mode:=ros \
  codec_out_mode:=shared_mem \
  codec_in_format:=jpeg \
  codec_out_format:=nv12 \
  codec_sub_topic:=/image \
  codec_pub_topic:=/hbmem_img \
  codec_input_framerate:="$FACE_CODEC_FPS" \
  >>"$FACE_LOG" 2>&1 &
echo $! >/tmp/hobot_codec_decode.pid
sleep 2

echo "[face-gemini] mono2d multitask (shared_mem, sync=${FACE_IS_SYNC_MODE}, image_gap=1, task_num=2)"
rm -f /tmp/face_bpu_pause.flag
# Expand vars now into watchdog (FACE_IS_SYNC_MODE / FACE_DUMP_RENDER).
cat >/tmp/mono2d_watchdog.sh <<WATCH
#!/usr/bin/env bash
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
# Prefer Orbbec UDP FastDDS so AI topics match Relancer; else TROS SHM.
if [[ -f /tmp/fastdds_udp_orbbec.xml ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
elif [[ -f /opt/tros/humble/lib/hobot_shm/config/shm_fastdds.xml ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE=/opt/tros/humble/lib/hobot_shm/config/shm_fastdds.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  export ROS_DISABLE_LOANED_MESSAGES=0
fi
cd /home/sunrise/face_landmarks_run
while true; do
  if [[ -f /tmp/face_bpu_pause.flag ]]; then
    sleep 1
    continue
  fi
  echo "[mono2d] start \$(date -Iseconds) sync=${FACE_IS_SYNC_MODE} dump=${FACE_DUMP_RENDER}" >>/tmp/mono2d_body.log
  ros2 run mono2d_body_detection mono2d_body_detection --ros-args \\
    --log-level warn \\
    -p is_shared_mem_sub:=1 \\
    -p is_sync_mode:=${FACE_IS_SYNC_MODE} \\
    -p dump_render_img:=${FACE_DUMP_RENDER} \\
    -p ai_msg_pub_topic_name:=/hobot_mono2d_body_detection \\
    -p model_file_name:=config/multitask_body_head_face_hand_kps_960x544.hbm \\
    -p model_type:=0 \\
    -p image_gap:=1 \\
    >>/tmp/mono2d_body.log 2>&1
  echo "[mono2d] exit=\$? \$(date -Iseconds) — restart in 2s" >>/tmp/mono2d_body.log
  sleep 2
done
WATCH
sed -i 's/\r$//' /tmp/mono2d_watchdog.sh
chmod +x /tmp/mono2d_watchdog.sh
nohup bash /tmp/mono2d_watchdog.sh >/dev/null 2>&1 &
echo $! >/tmp/mono2d_watchdog.pid
echo $! >/tmp/mono2d_body.pid
sleep 3

echo "[face-gemini] faceLandmark106pts (sync=${FACE_IS_SYNC_MODE}, task_num=4 hardcoded)"
nohup ros2 run face_landmarks_detection face_landmarks_detection --ros-args \
  --log-level warn \
  -p is_shared_mem_sub:=1 \
  -p is_sync_mode:="$FACE_IS_SYNC_MODE" \
  -p dump_render_img:="$FACE_DUMP_RENDER" \
  -p model_file_name:="$MODEL_LM" \
  -p ai_msg_pub_topic_name:=/hobot_face_landmarks_detection \
  -p ai_msg_sub_topic_name:=/hobot_mono2d_body_detection \
  >>"$FACE_LOG" 2>&1 &
echo $! >/tmp/face_landmarks_det.pid
echo $! >/tmp/face_landmarks_launch.pid
sleep 1

echo "[face-gemini] websocket :8000 (smart=/hobot_face_landmarks_detection — keypoints overlay ON)"
nohup ros2 launch websocket websocket.launch.py \
  websocket_image_topic:=/image \
  websocket_smart_topic:=/hobot_face_landmarks_detection \
  websocket_only_show_image:=False \
  websocket_output_fps:=8 \
  >>"$FACE_LOG" 2>&1 &

# Mouth: sensitive + handoff (kill old so :8011 binds).
for pid in $(pgrep -f '/home/sunrise/[m]outh_open_alert.py' || true); do
  kill -9 "$pid" 2>/dev/null || true
done
sleep 1
fuser -k 8011/tcp 2>/dev/null || true
export MOUTH_OPEN_THRESH="${MOUTH_OPEN_THRESH:-0.22}"
export MOUTH_CLOSE_THRESH="${MOUTH_CLOSE_THRESH:-0.14}"
export MOUTH_OPEN_CONFIRM_N="${MOUTH_OPEN_CONFIRM_N:-1}"
export MOUTH_HOLD_S="${MOUTH_HOLD_S:-0}"
export MOUTH_GAP_GRACE_S="${MOUTH_GAP_GRACE_S:-0.60}"
nohup python3 /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo $! >/tmp/mouth_open_alert.pid
if [[ -x /home/sunrise/inject_mouth_overlay.sh ]]; then
  bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi

# Cup sequential: idle until mouth handoff → pause face BPU → YOLO → depth.
# Orbbec must already be up (ui_restart starts Gemini UDP); do not relaunch MIPI.
for pid in $(pgrep -f '/home/sunrise/[c]up_stereo_distance.py' || true); do
  kill -9 "$pid" 2>/dev/null || true
done
sleep 1
export CUP_REQUIRE_MOUTH=1
export CUP_START_GEMINI_AT_BOOT=0
export CUP_FREEZE_FACE=1
export CUP_MJPEG_MAX_FPS="${CUP_MJPEG_MAX_FPS:-4}"
export CUP_LEFT_MAX_HZ="${CUP_LEFT_MAX_HZ:-4}"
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
