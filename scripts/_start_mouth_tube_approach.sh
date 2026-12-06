#!/usr/bin/env bash
# Autonomous mouth-tube pipeline: Face landmarks + Gemini depth + AIRBOT approach/PTP.
# Prioritizes mouth landmarks (keeps Face BPU). Does NOT start cup YOLO.
set -euo pipefail
export HOME=/home/sunrise
cd /home/sunrise

echo "=== [1] stop cup YOLO (keep Face + Gemini + usb0) ==="
pkill -9 -f 'cup_stereo_distance.py' 2>/dev/null || true
pkill -9 -f 'ee_teleop_bridge.py' 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
fuser -k 8013/tcp 2>/dev/null || true
pkill -9 -f 'mouth_approach_ptp.py' 2>/dev/null || true
rm -f /tmp/face_bpu_pause.flag /tmp/cup_seek_active.flag /tmp/airbot_estop.flag
rm -f /tmp/mouth_approach_status.json
# Yield vigiclient encode so Gemini USB stays free for Orbbec (do not touch usb0).
touch /tmp/vigi_yield_camera.flag
pkill -9 -f 'vigi-encode-gemini' 2>/dev/null || true
pkill -9 -f 'ffmpeg.*video6' 2>/dev/null || true
sleep 1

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

echo "=== [2] ensure Orbbec Gemini color+depth ==="
if ! pgrep -af 'orbbec_camera|gemini_330' | grep -v bash >/dev/null 2>&1; then
  chmod +x /home/sunrise/start_gemini_cup_pipeline.sh 2>/dev/null || true
  nohup bash /home/sunrise/start_gemini_cup_pipeline.sh >/tmp/cup_stereo_pipeline.log 2>&1 &
  echo $! >/tmp/cup_stereo_pipeline.pgid
  sleep 6
else
  echo "Gemini already running"
fi
timeout 6 ros2 topic hz /camera/depth/image_raw 2>&1 | head -6 || true

echo "=== [3] ensure Face Landmarks (BPU) ==="
# Resume Face if previously paused for YOLO.
rm -f /tmp/face_bpu_pause.flag
if ! pgrep -af 'face_landmarks_detection' | grep -v bash >/dev/null 2>&1; then
  echo "Face stack missing — launching bridge + mono2d + landmarks"
  RUN=/home/sunrise/face_landmarks_run
  mkdir -p "$RUN/config"
  MODEL_LM=/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm
  export FACE_HBMEM_W=960 FACE_HBMEM_H=544 FACE_BRIDGE_FPS=5 FACE_JPEG_QUALITY=45
  if ! pgrep -af 'gemini_bridge_960' | grep -v bash >/dev/null 2>&1; then
    nohup python3 /home/sunrise/gemini_bridge_960.py >/tmp/gemini_bridge_960.log 2>&1 &
    echo $! >/tmp/gemini_bridge_960.pid
    sleep 2
  fi
  if ! pgrep -af 'hobot_codec_decode|hobot_codec' | grep -v bash >/dev/null 2>&1; then
    nohup ros2 launch hobot_codec hobot_codec_decode.launch.py \
      codec_in_mode:=ros codec_out_mode:=shared_mem \
      codec_in_format:=jpeg codec_out_format:=nv12 \
      codec_sub_topic:=/image codec_pub_topic:=/hbmem_img \
      codec_input_framerate:=5 \
      >/tmp/face_landmarks_gemini.log 2>&1 &
    sleep 2
  fi
  if ! pgrep -af 'mono2d_body_detection' | grep -v bash >/dev/null 2>&1; then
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
fi
cd /home/sunrise/face_landmarks_run
while true; do
  if [[ -f /tmp/face_bpu_pause.flag ]]; then sleep 1; continue; fi
  ros2 run mono2d_body_detection mono2d_body_detection --ros-args \
    --log-level warn \
    -p is_shared_mem_sub:=1 \
    -p ai_msg_pub_topic_name:=/hobot_mono2d_body_detection \
    -p model_file_name:=config/multitask_body_head_face_hand_kps_960x544.hbm \
    -p model_type:=0 -p image_gap:=1 \
    >>/tmp/mono2d_body.log 2>&1
  sleep 2
done
WATCH
    sed -i 's/\r$//' /tmp/mono2d_watchdog.sh
    chmod +x /tmp/mono2d_watchdog.sh
    nohup bash /tmp/mono2d_watchdog.sh >/dev/null 2>&1 &
    echo $! >/tmp/mono2d_watchdog.pid
    sleep 2
  fi
  nohup ros2 run face_landmarks_detection face_landmarks_detection --ros-args \
    --log-level warn \
    -p is_shared_mem_sub:=1 \
    -p model_file_name:="$MODEL_LM" \
    -p ai_msg_pub_topic_name:=/hobot_face_landmarks_detection \
    -p ai_msg_sub_topic_name:=/hobot_mono2d_body_detection \
    >>/tmp/face_landmarks_gemini.log 2>&1 &
  echo $! >/tmp/face_landmarks_det.pid
  sleep 2
else
  echo "Face landmarks already running"
fi

echo "=== [4] mouth alert (optional overlay :8011) + approach :8013 ==="
# Keep mouth_open_alert for Face UI badge; it no longer drives cup YOLO here.
if ! pgrep -af 'mouth_open_alert.py' | grep -v bash >/dev/null 2>&1; then
  export MOUTH_HTTP_PORT=8011
  export MOUTH_OPEN_THRESH=0.28
  nohup python3 /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
  echo $! >/tmp/mouth_open_alert.pid
fi

# Deployed copies: prefer ~/ then repo scripts.
APP=""
for cand in \
  /home/sunrise/mouth_approach_ptp.py \
  /home/sunrise/vigibot-airbot/scripts/mouth_approach_ptp.py
do
  if [[ -f "$cand" ]]; then APP="$cand"; break; fi
done
if [[ -z "$APP" ]]; then
  echo "ERROR: mouth_approach_ptp.py not found"
  exit 1
fi
# Sync airbot package if repo present.
if [[ -d /home/sunrise/vigibot-airbot/scripts/airbot ]]; then
  mkdir -p /home/sunrise/airbot
  cp -a /home/sunrise/vigibot-airbot/scripts/airbot/*.py /home/sunrise/airbot/ 2>/dev/null || true
fi

export AUTO_MODE=mouth_tube
export AIRBOT_ENABLE=1
export AIRBOT_DRY_RUN="${AIRBOT_DRY_RUN:-0}"
export AIRBOT_FORCE_LIVE=1
export AIRBOT_HOST="${AIRBOT_HOST:-192.168.25.201}"
export AIRBOT_PORT="${AIRBOT_PORT:-50071}"
export AIRBOT_CLIENT_NAME="${AIRBOT_CLIENT_NAME:-rdk-mouth-tube-$$}"
export AIRBOT_GRASP_Z_M=0.20
export AIRBOT_SERVO_MAX_STEP_M=0.010
export MOUTH_APPROACH_Z_M=0.20
export MOUTH_APPROACH_Z_TOL_M=0.025
export MOUTH_APPROACH_PTP_M=0.18
export MOUTH_APPROACH_PTP_MAX_M=0.20
export MOUTH_APPROACH_HTTP_PORT=8013
export MOUTH_APPROACH_STATUS_JSON=/tmp/mouth_approach_status.json
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/scripts:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"

: >/tmp/mouth_approach_ptp.log
nohup python3 "$APP" >/tmp/mouth_approach_ptp.log 2>&1 &
echo $! >/tmp/mouth_approach_ptp.pid
sleep 3

# Inject approach overlay into Face UI if helper exists / nginx www.
if [[ -x /home/sunrise/inject_mouth_overlay.sh ]]; then
  bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi
# Best-effort: append approach overlay script tag into websocket index if present.
for idx in \
  /opt/tros/humble/lib/websocket/webservice/www/index.html \
  /home/sunrise/websocket_www/index.html
do
  if [[ -f "$idx" ]] && ! grep -q 'mouth_approach\|:8013/overlay' "$idx" 2>/dev/null; then
    cp -n "$idx" "${idx}.bak_mouth_tube" 2>/dev/null || true
    sed -i 's|</body>|<script src="http://127.0.0.1:8013/overlay.js"></script></body>|' "$idx" 2>/dev/null || true
  fi
done

echo "=== VERIFY ==="
ss -ltn | grep -E ':8000|:8011|:8013|:8015' || true
echo "--- approach status ---"
curl -sS --max-time 2 http://127.0.0.1:8013/status || true
echo
echo "--- procs ---"
pgrep -af 'mouth_approach_ptp|face_landmarks_detection|mono2d_body|gemini_bridge|orbbec|mouth_open' \
  | grep -v bash | head -20 || true
echo "--- log ---"
tail -n 15 /tmp/mouth_approach_ptp.log || true
echo "DONE mouth_tube"
echo "Ops: curl http://192.168.128.10:8013/status"
echo "E-stop: touch /tmp/airbot_estop.flag"
echo "Stop: bash /home/sunrise/_stop_mouth_tube_approach.sh"
