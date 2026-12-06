#!/usr/bin/env bash
# Bring up Face Landmarks (Gemini) + mouth + cup YOLO with AIRBOT 2D follow.
# Frees Orbbec from vigiclient encode (USB net / usb0 stays up).
set -euo pipefail
export HOME=/home/sunrise
cd /home/sunrise

echo "=== [1] free Gemini camera (keep usb0) ==="
# Yield flag so a restarted encoder idles instead of grabbing /dev/video6.
touch /tmp/vigi_yield_camera.flag
# Stop vigiclient video path only — do not touch usb0 networking.
systemctl stop vigiclient 2>/dev/null || true
pkill -9 -f 'vigi-encode-gemini' 2>/dev/null || true
pkill -9 -f 'vigi-encode-rdk' 2>/dev/null || true
pkill -9 -f 'ffmpeg.*video6' 2>/dev/null || true
pkill -9 -f 'ffmpeg.*video7' 2>/dev/null || true
sleep 2

echo "=== [2] stop stale face/cup (keep airbot teleop :8015) ==="
for pat in \
  'cup_stereo_distance.py' \
  'mouth_open_alert.py' \
  'gemini_bridge_960.py' \
  'face_gemini_pipeline.py' \
  'mono2d_watchdog' \
  '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' \
  '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' \
  '/opt/tros/humble/lib/websocket/websocket' \
  'hobot_codec_republish' \
  'ros2 launch face_landmarks' \
  'ros2 launch websocket' \
  'ros2 launch hobot_codec' \
  'orbbec_camera' \
  'gemini_330' \
  'start_gemini_cup_pipeline'
do
  pgrep -af "$pat" | awk '{print $1}' | while read -r p; do
    kill -9 "$p" 2>/dev/null || true
  done || true
done
fuser -k 8000/tcp 2>/dev/null || true
fuser -k 8011/tcp 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
for pid in $(pgrep -f './sbin/nginx -p' || true); do kill "$pid" 2>/dev/null || true; done
rm -f /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag \
  /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid /tmp/airbot_estop.flag
sleep 2

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
CFG=/opt/tros/humble/lib/hobot_shm/config/shm_fastdds.xml
if [[ -f "$CFG" ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE="$CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  export ROS_DISABLE_LOANED_MESSAGES=0
fi

echo "=== [3] Orbbec Gemini color+depth ==="
chmod +x /home/sunrise/start_gemini_cup_pipeline.sh 2>/dev/null || true
nohup bash /home/sunrise/start_gemini_cup_pipeline.sh >/tmp/cup_stereo_pipeline.log 2>&1 &
echo $! >/tmp/cup_stereo_pipeline.pgid
sleep 6
timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | head -8 || true

echo "=== [4] Face Landmarks on Gemini (/image → :8000) ==="
# Prefer the dedicated gemini face launcher if present (without its cup restart).
RUN=/home/sunrise/face_landmarks_run
mkdir -p "$RUN/config"
cp -n /opt/tros/humble/share/face_landmarks_detection/config/* "$RUN/config/" 2>/dev/null || true
cp -n /opt/tros/humble/lib/mono2d_body_detection/config/multitask_body_head_face_hand_kps_960x544.hbm "$RUN/config/" 2>/dev/null || true
cp -n /opt/tros/humble/lib/mono2d_body_detection/config/iou2*.json "$RUN/config/" 2>/dev/null || true
MODEL_LM=/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm
export FACE_HBMEM_W=960 FACE_HBMEM_H=544 FACE_BRIDGE_FPS=5 FACE_JPEG_QUALITY=45
cd "$RUN"
rm -f /tmp/face_bpu_pause.flag
nohup python3 /home/sunrise/gemini_bridge_960.py >/tmp/gemini_bridge_960.log 2>&1 &
echo $! >/tmp/gemini_bridge_960.pid
sleep 2
nohup ros2 launch hobot_codec hobot_codec_decode.launch.py \
  codec_in_mode:=ros codec_out_mode:=shared_mem \
  codec_in_format:=jpeg codec_out_format:=nv12 \
  codec_sub_topic:=/image codec_pub_topic:=/hbmem_img \
  codec_input_framerate:=5 \
  >/tmp/face_landmarks_gemini.log 2>&1 &
echo $! >/tmp/hobot_codec_decode.pid
sleep 2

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
  if [[ -f /tmp/face_bpu_pause.flag ]]; then sleep 1; continue; fi
  echo "[mono2d] start $(date -Iseconds)" >>/tmp/mono2d_body.log
  ros2 run mono2d_body_detection mono2d_body_detection --ros-args \
    --log-level warn \
    -p is_shared_mem_sub:=1 \
    -p ai_msg_pub_topic_name:=/hobot_mono2d_body_detection \
    -p model_file_name:=config/multitask_body_head_face_hand_kps_960x544.hbm \
    -p model_type:=0 -p image_gap:=1 \
    >>/tmp/mono2d_body.log 2>&1
  echo "[mono2d] exit=$? $(date -Iseconds)" >>/tmp/mono2d_body.log
  sleep 2
done
WATCH
sed -i 's/\r$//' /tmp/mono2d_watchdog.sh
chmod +x /tmp/mono2d_watchdog.sh
: >/tmp/mono2d_body.log
nohup bash /tmp/mono2d_watchdog.sh >/dev/null 2>&1 &
echo $! >/tmp/mono2d_watchdog.pid
sleep 3

nohup ros2 run face_landmarks_detection face_landmarks_detection --ros-args \
  --log-level warn \
  -p is_shared_mem_sub:=1 \
  -p model_file_name:="$MODEL_LM" \
  -p ai_msg_pub_topic_name:=/hobot_face_landmarks_detection \
  -p ai_msg_sub_topic_name:=/hobot_mono2d_body_detection \
  >>/tmp/face_landmarks_gemini.log 2>&1 &
echo $! >/tmp/face_landmarks_det.pid
sleep 1

nohup ros2 launch websocket websocket.launch.py \
  websocket_image_topic:=/image \
  websocket_smart_topic:=/hobot_face_landmarks_detection \
  websocket_only_show_image:=False \
  websocket_output_fps:=0 \
  >>/tmp/face_landmarks_gemini.log 2>&1 &
sleep 4

echo "=== [5] mouth + cup follow (AIRBOT live, 2D) ==="
export MOUTH_OPEN_THRESH=0.28
export MOUTH_CLOSE_THRESH=0.16
export MOUTH_OPEN_CONFIRM_N=3
export MOUTH_HTTP_PORT=8011
export CUP_REQUIRE_MOUTH=1
export CUP_START_GEMINI_AT_BOOT=0
export CUP_AUTO_START_STEREO=1
export CUP_FREEZE_FACE=1
export CUP_CLASS_NAMES="cup,bottle,wine glass,bowl"
export CUP_SCORE_TH=0.15
export CUP_CONFIRM_N=1
export CUP_SEEK_TIMEOUT_S=180
export CUP_FOUND_HOLD_S=30
export CUP_FOUND_MAX_S=0
export CUP_MJPEG_MAX_FPS=10
export CUP_LEFT_MAX_HZ=8
export CUP_STEREO_SCRIPT=/home/sunrise/start_gemini_cup_pipeline.sh
export AIRBOT_ENABLE=1
export AIRBOT_AUTO_APPROACH=1
export AIRBOT_FOLLOW_2D=1
export AIRBOT_FOLLOW_ONLY=1
export AIRBOT_DRY_RUN=0
export AIRBOT_FORCE_LIVE=1
export AIRBOT_HOST=192.168.25.201
export AIRBOT_PORT=50071
export AIRBOT_CLIENT_NAME="${AIRBOT_CLIENT_NAME:-rdk-x5-cup-follow}"
export AIRBOT_FOLLOW_GAIN=0.55
export AIRBOT_FOLLOW_DEADZONE=0.06
export AIRBOT_FOLLOW_MAX_STEP_M=0.010
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"

nohup python3 /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo $! >/tmp/mouth_open_alert.pid
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo $! >/tmp/cup_stereo_distance.pid
if [[ -x /home/sunrise/inject_mouth_overlay.sh ]]; then
  bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi
sleep 4

echo "=== [6] release teleop lease, trigger cup seek ==="
# Teleop holds a unique gRPC client; stop it so cup can acquire live control.
pkill -f ee_teleop_bridge.py 2>/dev/null || true
sleep 1
# Force rising-edge seek now (user asked arm follow cup immediately).
rm -f /tmp/mouth_open_alert.flag
sleep 0.3
echo '{"src":"arm_follow_boot","ts":'"$(date +%s)"'}' >/tmp/mouth_open_alert.flag

sleep 5
echo "=== VERIFY ==="
ss -ltn | grep -E ':8000|:8011|:8012|:8015' || true
echo "--- face ---"
curl -sS --max-time 2 -o /dev/null -w 'face_ui_http=%{http_code}\n' http://127.0.0.1:8000/TogetheROS/ || true
echo "--- mouth ---"
curl -sS --max-time 2 http://127.0.0.1:8011/status || true
echo
echo "--- cup ---"
cat /tmp/cup_seek_status.json 2>/dev/null || true
echo
echo "--- teleop ---"
curl -sS --max-time 2 http://127.0.0.1:8015/status || true
echo
echo "--- procs ---"
pgrep -af 'gemini_bridge|mono2d_body|face_landmarks_detection|mouth_open|cup_stereo|orbbec|websocket|nginx' | grep -v 'bash -c' | head -25
echo "--- logs ---"
tail -n 8 /tmp/cup_stereo_distance.log || true
tail -n 5 /tmp/mouth_open_alert.log || true
tail -n 5 /tmp/gemini_bridge_960.log || true
echo "DONE"
