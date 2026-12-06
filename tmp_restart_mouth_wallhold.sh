#!/bin/bash
# Restart mouth_open_alert with ROS/TROS + wall-clock hold env.
set +e
export HOME=/home/sunrise

ph=$(python3 - <<'PY'
import json, urllib.request
try:
    d = json.load(urllib.request.urlopen("http://127.0.0.1:8011/status", timeout=2))
    print(d.get("cup_phase") or "?")
except Exception:
    print("down")
PY
)
echo "cup_phase=$ph"
case "$ph" in
  approach|grasp|grasping|centering|yolo_seek|seek|move|closing|lift)
    echo "ABORT: cup mid-action phase=$ph — leave mouth alone"
    exit 2
    ;;
esac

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

export MOUTH_OPEN_THRESH="${MOUTH_OPEN_THRESH:-0.22}"
export MOUTH_CLOSE_THRESH="${MOUTH_CLOSE_THRESH:-0.14}"
export MOUTH_OPEN_CONFIRM_N="${MOUTH_OPEN_CONFIRM_N:-1}"
export MOUTH_HOLD_S="${MOUTH_HOLD_S:-0}"
export MOUTH_GAP_GRACE_S="${MOUTH_GAP_GRACE_S:-0.60}"
export MOUTH_HTTP_PORT="${MOUTH_HTTP_PORT:-8011}"

chmod +x /home/sunrise/mouth_open_alert.py /home/sunrise/start_mouth_open_alert.sh
pkill -9 -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
fuser -k 8011/tcp 2>/dev/null || true
sleep 1
: >/tmp/mouth_open_alert.log
nohup python3 -u /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo $! >/tmp/mouth_open_alert.pid
echo "mouth_pid=$!"
sleep 3

echo "=== STATUS ==="
curl -sS --max-time 3 http://127.0.0.1:8011/status || echo "status curl failed"
echo
echo "=== LOG ==="
tail -20 /tmp/mouth_open_alert.log || true
echo "=== PGREP ==="
pgrep -af '/home/sunrise/mouth_open_alert.py' | grep -v pgrep || true
echo "=== ENV HOLD ==="
tr '\0' '\n' < /proc/$(cat /tmp/mouth_open_alert.pid)/environ 2>/dev/null \
  | grep -E 'MOUTH_(HOLD|GAP|OPEN_CONFIRM|OPEN_THRESH|CLOSE)' | sort || true
