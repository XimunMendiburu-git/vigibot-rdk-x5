#!/bin/bash
# Targeted unblock: stop cup CPU hog → soft-reface RAW@5 sync=1 → restart cup throttled.
set +e
export HOME=/home/sunrise
LOG=/tmp/unblock_face.log
: >"$LOG"
exec > >(tee -a "$LOG") 2>&1
echo "==== $(date -Iseconds) UNBLOCK BEGIN ===="

curl -sS --max-time 3 -X POST -H 'Content-Type: application/json' -d '{}' \
  http://127.0.0.1:8014/api/yield -w '\nyield=%{http_code}\n' || true

rm -f /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/airbot_estop.flag

# Stop cup first — frees ~1+ CPU cores so landmarks can resync
pkill -9 -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
pkill -9 -f 'cup_stereo_distance.py' 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid
sleep 2

export FACE_BRIDGE_FPS=5
export FACE_JPEG_QUALITY=45
export FACE_COLOR_COMPRESSED=0
export FACE_IS_SYNC_MODE=1
export CUP_LEFT_MAX_HZ=2
export CUP_MJPEG_MAX_FPS=2
export CUP_INFER_EVERY=2
export CUP_REQUIRE_MOUTH=1
export CUP_FREEZE_FACE=1
export CUP_START_GEMINI_AT_BOOT=0
export CUP_KEEP_YOLO_WARM=1
export CUP_PRELOAD_YOLO=1
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

hard_kill() {
  local pat="$1"
  pgrep -af "$pat" 2>/dev/null | while read -r line; do
    local p="${line%% *}"
    case "$line" in
      *unblock_face*|*soft_reface*) continue ;;
      *orbbec*|camera_container|*gemini_330*|airbot_manual_ui*) continue ;;
    esac
    echo "kill $p ($pat)"
    kill -9 "$p" 2>/dev/null || true
  done
}

for pat in \
  'gemini_bridge_960.py' \
  'mono2d_watchdog' \
  '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' \
  '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' \
  'hobot_codec_republish' \
  '/opt/tros/humble/lib/websocket/websocket' \
  'ros2 launch hobot_codec' \
  'ros2 launch websocket' \
  'ros2 run face_landmarks_detection' \
  'ros2 run mono2d_body_detection' \
  '/home/sunrise/mouth_open_alert.py' \
  './sbin/nginx -p'
do
  hard_kill "$pat"
done
fuser -k 8000/tcp 8011/tcp 8012/tcp 2>/dev/null || true
sleep 2

if ! pgrep -f 'camera_container' >/dev/null; then
  echo "FATAL: Orbbec camera_container missing — abort"
  exit 1
fi
echo "Orbbec still up; settling CPU 4s..."
sleep 4
ps -eo pid,pcpu,args --sort=-pcpu | head -8

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u

bash /home/sunrise/start_face_landmarks_gemini.sh
sleep 10

# Mouth should come from face start; ensure alive with ROS env
if ! pgrep -f '/home/sunrise/mouth_open_alert.py' >/dev/null; then
  echo "starting mouth explicitly"
  export MOUTH_OPEN_THRESH=0.28 MOUTH_CLOSE_THRESH=0.16 MOUTH_OPEN_CONFIRM_N=3
  nohup python3 -u /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
  echo $! >/tmp/mouth_open_alert.pid
  sleep 3
fi

# Restart cup throttled (keep UI :8014)
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill -9 "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
  rm -f /tmp/cup_stereo_distance.pid
fi
hard_kill 'cup_stereo_distance.py'
fuser -k 8012/tcp 2>/dev/null || true
sleep 1
bash /home/sunrise/start_cup_seek.sh
sleep 5

# Ensure UI still up
if ! curl -s -o /dev/null --max-time 2 http://127.0.0.1:8014/; then
  export AIRBOT_FORCE_LIVE=1 AIRBOT_DRY_RUN=0
  bash /home/sunrise/start_airbot_manual_ui.sh 2>/dev/null || true
  sleep 2
fi

echo "=== VERIFY ==="
for p in 8000 8011 8012 8014; do
  echo -n ":$p "; curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 http://127.0.0.1:$p/ || echo fail
done
echo "--- mouth ---"
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
sleep 8
echo "--- mouth after settle ---"
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
echo "--- landmarks recent ---"
tail -30 /tmp/face_landmarks_gemini.log | grep -c 'find ai ts' || true
tail -15 /tmp/face_landmarks_gemini.log | grep -E 'find ai ts|input fps|out fps' | tail -10
echo "--- mouth STAGE ---"
tail -8 /tmp/mouth_open_alert.log
echo "--- bridge ---"
tail -4 /tmp/gemini_bridge_960.log
echo "--- CPU ---"
ps -eo pid,pcpu,args --sort=-pcpu | head -10
echo "pause=$([ -f /tmp/face_bpu_pause.flag ] && echo YES || echo NO)"
cat /tmp/cup_seek_status.json; echo
echo "==== $(date -Iseconds) UNBLOCK END ===="
