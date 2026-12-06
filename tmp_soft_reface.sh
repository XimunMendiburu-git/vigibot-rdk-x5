#!/bin/bash
# Soft reface: keep Orbbec USB, redeploy face+mouth+cup+UI with pinned FACE_*.
set +e
export HOME=/home/sunrise
LOG=/tmp/soft_reface.log
exec >"$LOG" 2>&1
echo "==== $(date -Iseconds) soft_reface BEGIN ===="

curl -sS --max-time 3 -X POST -H 'Content-Type: application/json' -d '{}' \
  http://127.0.0.1:8014/api/yield -w '\nyield=%{http_code}\n' || true
sleep 1

export FACE_BRIDGE_FPS=5
export FACE_JPEG_QUALITY=45
export FACE_COLOR_COMPRESSED=0
export FACE_IS_SYNC_MODE=1
export CUP_LEFT_MAX_HZ=4
export CUP_MJPEG_MAX_FPS=4
export CUP_REQUIRE_MOUTH=1
export CUP_FREEZE_FACE=1
export CUP_START_GEMINI_AT_BOOT=0
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1
rm -f /tmp/face_bpu_pause.flag

hard_kill() {
  local pat="$1"
  pgrep -af "$pat" 2>/dev/null | while read -r line; do
    local p="${line%% *}"
    case "$line" in
      *soft_reface*) continue ;;
      *orbbec*|camera_container|*gemini_330*) continue ;;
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
  'cup_stereo_distance.py' \
  '/home/sunrise/mouth_open_alert.py' \
  './sbin/nginx -p'
do
  hard_kill "$pat"
done
fuser -k 8000/tcp 8011/tcp 8012/tcp 2>/dev/null || true
sleep 2

# Orbbec must still be up
if ! pgrep -f 'camera_container' >/dev/null; then
  echo "FATAL: Orbbec camera_container missing — abort soft reface"
  exit 1
fi
echo "Orbbec still up"

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u

bash /home/sunrise/start_face_landmarks_gemini.sh
sleep 8

# Prefer start_cup_seek env (grasp params) — kills+restarts if face already started cup
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill -9 "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
  rm -f /tmp/cup_stereo_distance.pid
fi
hard_kill 'cup_stereo_distance.py'
fuser -k 8012/tcp 2>/dev/null || true
sleep 1
bash /home/sunrise/start_cup_seek.sh
sleep 3

export AIRBOT_FORCE_LIVE=1 AIRBOT_DRY_RUN=0
bash /home/sunrise/start_airbot_manual_ui.sh 2>/dev/null || true
sleep 2

echo "=== verify ==="
for p in 8000 8011 8012 8014; do
  echo -n ":$p "; curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 http://127.0.0.1:$p/ || echo fail
done
echo "--- bridge ---"
tail -5 /tmp/gemini_bridge_960.log
echo "--- mouth ---"
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
echo "--- sync/cpu ---"
pgrep -af 'is_sync_mode' | head -5
ps -eo pid,pcpu,args --sort=-pcpu | head -10
sleep 6
echo "--- mouth after settle ---"
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
tail -8 /tmp/mouth_open_alert.log
tail -10 /tmp/face_landmarks_gemini.log | grep -E 'find ai ts|input fps|is_sync' | tail -8
echo "==== $(date -Iseconds) soft_reface END ===="
