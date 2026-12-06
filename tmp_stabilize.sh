#!/bin/bash
set +e
export HOME=/home/sunrise
echo "==== $(date -Iseconds) stabilize ===="

# Kill stray probe shells left by other sessions
pkill -9 -f 'STEP_PAUSE|PHASE_LATENCY|sleep 45' 2>/dev/null || true

# Wait cup leave approach/grasp (max ~40s) OR force idle by clearing mouth flag
for i in 1 2 3 4 5 6 7 8; do
  ph=$(python3 - <<'PY'
import json,urllib.request
try:
  d=json.load(urllib.request.urlopen('http://127.0.0.1:8011/status', timeout=2))
  print(d.get('cup_phase') or '?')
except Exception as e:
  print('?')
PY
)
  echo "cup_phase=$ph"
  [ "$ph" = "idle" ] && break
  sleep 5
done

# Clear handoff leftovers
rm -f /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag

# Dedup UI — keep newest listening on 8014
mapfile -t uis < <(pgrep -f 'airbot_manual_ui.py' || true)
echo "uis=${uis[*]}"
keep=$(ss -tlnp | awk '/:8014/ {match($0,/pid=[0-9]+/); if(RSTART){print substr($0,RSTART+4,RLENGTH-4); exit}}')
echo "ui_keep=$keep"
if [ -z "$keep" ]; then
  for p in "${uis[@]}"; do kill -9 "$p" 2>/dev/null || true; done
  export AIRBOT_FORCE_LIVE=1 AIRBOT_DRY_RUN=0
  bash /home/sunrise/start_airbot_manual_ui.sh
  sleep 2
else
  for p in "${uis[@]}"; do
    [ "$p" = "$keep" ] && continue
    echo "kill dup ui $p"
    kill -9 "$p" 2>/dev/null || true
  done
fi

# Restart mouth so alert latch clears (cup idle) — must source ROS/TROS (rclpy)
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
UDP_CFG="${FASTRTPS_DEFAULT_PROFILES_FILE:-/tmp/fastdds_udp_orbbec.xml}"
if [[ -f "$UDP_CFG" ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE="$UDP_CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
fi
pkill -9 -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
fuser -k 8011/tcp 2>/dev/null || true
sleep 1
export MOUTH_OPEN_THRESH="${MOUTH_OPEN_THRESH:-0.28}"
export MOUTH_CLOSE_THRESH="${MOUTH_CLOSE_THRESH:-0.16}"
export MOUTH_OPEN_CONFIRM_N="${MOUTH_OPEN_CONFIRM_N:-3}"
nohup python3 -u /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo $! >/tmp/mouth_open_alert.pid
echo mouth=$!
sleep 3

# Ensure face BPU up
if ! pgrep -f '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' >/dev/null; then
  export FACE_BRIDGE_FPS=5 FACE_JPEG_QUALITY=45 FACE_COLOR_COMPRESSED=0 FACE_IS_SYNC_MODE=1
  export RMW_IMPLEMENTATION=rmw_fastrtps_cpp FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml RMW_FASTRTPS_USE_QOS_FROM_XML=1
  bash /home/sunrise/resume_face_bpu.sh
  sleep 6
fi

# Dedup cup
mapfile -t cups < <(pgrep -f '/home/sunrise/cup_stereo_distance.py' || true)
keepc=$(ss -tlnp | awk '/:8012/ {match($0,/pid=[0-9]+/); if(RSTART){print substr($0,RSTART+4,RLENGTH-4); exit}}')
echo "cups=${cups[*]} keepc=$keepc"
for p in "${cups[@]}"; do
  [ -n "$keepc" ] && [ "$p" != "$keepc" ] && kill -9 "$p" 2>/dev/null && echo "kill dup cup $p"
done
if [ -z "$keepc" ]; then
  bash /home/sunrise/start_cup_seek.sh
  sleep 3
fi

sleep 8
echo "=== FINAL STATUS ==="
for p in 8000 8011 8012 8014; do
  echo -n ":$p "; curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 http://127.0.0.1:$p/
done
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
echo "--- PIDs ---"
printf 'orbbec=%s cam=%s bridge=%s codec=%s mono2d=%s landmarks=%s mouth=%s cup=%s ui=%s\n' \
  "$(pgrep -n -f 'ros2 launch orbbec_camera' || echo -)" \
  "$(pgrep -n -f 'component_container' || echo -)" \
  "$(pgrep -n -f 'gemini_bridge_960.py' || echo -)" \
  "$(pgrep -n -f hobot_codec_republish || echo -)" \
  "$(pgrep -n -f '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' || echo -)" \
  "$(pgrep -n -f '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' || echo -)" \
  "$(pgrep -n -f mouth_open_alert.py || echo -)" \
  "$(pgrep -n -f cup_stereo_distance.py || echo -)" \
  "$(pgrep -n -f airbot_manual_ui.py || echo -)"
ps -eo pid,pcpu,args --sort=-pcpu | head -9
tail -5 /tmp/mouth_open_alert.log
tail -3 /tmp/gemini_bridge_960.log
pgrep -af 'is_sync_mode:=1' | grep -v pgrep | head -4
ls /tmp/face_bpu_pause.flag 2>/dev/null || echo 'no pause flag'
echo "==== done ===="
