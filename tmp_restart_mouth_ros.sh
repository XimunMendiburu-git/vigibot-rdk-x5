#!/bin/bash
set +e
export HOME=/home/sunrise

# Safety: do not restart mouth mid-grasp
ph=$(python3 - <<'PY'
import json,urllib.request
try:
  d=json.load(urllib.request.urlopen('http://127.0.0.1:8011/status', timeout=2))
  print(d.get('cup_phase') or '?')
except Exception:
  # :8011 down — try cup process status file / :8012 root only
  print('down')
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

# FACE pins (do not poison Relancer children)
export FACE_BRIDGE_FPS=5
export FACE_COLOR_COMPRESSED=0
export FACE_IS_SYNC_MODE=1

export MOUTH_OPEN_THRESH="${MOUTH_OPEN_THRESH:-0.28}"
export MOUTH_CLOSE_THRESH="${MOUTH_CLOSE_THRESH:-0.16}"
export MOUTH_OPEN_CONFIRM_N="${MOUTH_OPEN_CONFIRM_N:-3}"

pkill -9 -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
fuser -k 8011/tcp 2>/dev/null || true
sleep 1
: >/tmp/mouth_open_alert.log
nohup python3 -u /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo $! >/tmp/mouth_open_alert.pid
echo mouth=$!
sleep 4

echo "=== HTTP ==="
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:$p/")
  echo ":$p -> $code"
done
echo "=== status code ==="
curl -s -o /tmp/mouth_status.json -w 'status_http=%{http_code}\n' --max-time 3 http://127.0.0.1:8011/status
echo "=== status body ==="
cat /tmp/mouth_status.json; echo
echo "=== pid ==="
pgrep -af '/home/sunrise/mouth_open_alert.py' | grep -v pgrep || true
echo "=== log ==="
tail -10 /tmp/mouth_open_alert.log
