#!/bin/bash
set +e
export HOME=/home/sunrise
LOG=/tmp/revive_tail.log
exec >"$LOG" 2>&1
echo "==== $(date -Iseconds) revive_tail BEGIN ===="

# Clear stale mouth handoff / pause so face can run again after cup death.
rm -f /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag
rm -f /tmp/cup_seek_status.json

export FACE_BRIDGE_FPS=5 FACE_JPEG_QUALITY=45 FACE_COLOR_COMPRESSED=0 FACE_IS_SYNC_MODE=1
export CUP_LEFT_MAX_HZ=4 CUP_MJPEG_MAX_FPS=4 CUP_REQUIRE_MOUTH=1 CUP_FREEZE_FACE=1
export CUP_START_GEMINI_AT_BOOT=0 CUP_KEEP_YOLO_WARM=1 CUP_PRELOAD_YOLO=1
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u

echo "=== restart bridge with new throttle ==="
pkill -9 -f 'gemini_bridge_960.py' 2>/dev/null || true
sleep 1
nohup env RMW_IMPLEMENTATION=rmw_fastrtps_cpp \
  FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml \
  RMW_FASTRTPS_USE_QOS_FROM_XML=1 \
  FACE_BRIDGE_FPS=5 FACE_JPEG_QUALITY=45 FACE_COLOR_COMPRESSED=0 \
  python3 -u /home/sunrise/gemini_bridge_960.py >/tmp/gemini_bridge_960.log 2>&1 &
echo $! >/tmp/gemini_bridge_960.pid
echo bridge=$!
sleep 2

echo "=== ensure codec ==="
if ! pgrep -f hobot_codec_republish >/dev/null; then
  nohup ros2 launch hobot_codec hobot_codec_decode.launch.py \
    codec_in_mode:=ros codec_out_mode:=shared_mem codec_in_format:=jpeg \
    codec_out_format:=nv12 codec_sub_topic:=/image codec_pub_topic:=/hbmem_img \
    codec_input_framerate:=30 >>/tmp/face_landmarks_gemini.log 2>&1 &
  echo codec_launch=$!
  sleep 2
fi

echo "=== resume face BPU ==="
bash /home/sunrise/resume_face_bpu.sh
sleep 5

echo "=== mouth (restart clean) ==="
pkill -9 -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
fuser -k 8011/tcp 2>/dev/null || true
sleep 1
nohup python3 -u /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo $! >/tmp/mouth_open_alert.pid
echo mouth=$!
sleep 2

echo "=== cup via start_cup_seek ==="
pkill -9 -f 'cup_stereo_distance.py' 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid
sleep 1
# unbuffered python log
export PYTHONUNBUFFERED=1
bash /home/sunrise/start_cup_seek.sh
# If start_cup_seek uses plain python3, patch by restarting with -u if needed
sleep 2
if pgrep -f 'cup_stereo_distance.py' >/dev/null; then
  echo cup_ok pid=$(pgrep -n -f cup_stereo_distance.py)
else
  echo cup_MISSING — manual start
  nohup env PYTHONUNBUFFERED=1 CUP_REQUIRE_MOUTH=1 CUP_FREEZE_FACE=1 CUP_LEFT_MAX_HZ=4 \
    CUP_MJPEG_MAX_FPS=4 CUP_KEEP_YOLO_WARM=1 CUP_PRELOAD_YOLO=1 \
    AIRBOT_ENABLE=1 AIRBOT_FORCE_LIVE=1 \
    python3 -u /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
  echo $! >/tmp/cup_stereo_distance.pid
  echo cup_manual=$!
fi
sleep 3

echo "=== UI ==="
curl -sS --max-time 2 -X POST -H 'Content-Type: application/json' -d '{}' \
  http://127.0.0.1:8014/api/yield >/dev/null 2>&1 || true
export AIRBOT_FORCE_LIVE=1 AIRBOT_DRY_RUN=0
bash /home/sunrise/start_airbot_manual_ui.sh
sleep 3

echo "=== FINAL ==="
for p in 8000 8011 8012 8014; do
  echo -n ":$p "; curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 http://127.0.0.1:$p/ || echo fail
done
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
pgrep -af 'gemini_bridge_960|mouth_open_alert|cup_stereo_distance|airbot_manual_ui|mono2d_body_detection/mono2d|face_landmarks_detection/face|hobot_codec_republish|camera_container' | grep -v pgrep | head -20
ps -eo pid,pcpu,args --sort=-pcpu | head -10
tail -6 /tmp/gemini_bridge_960.log
tail -8 /tmp/mouth_open_alert.log
tail -15 /tmp/cup_stereo_distance.log
echo "==== $(date -Iseconds) revive_tail END ===="
