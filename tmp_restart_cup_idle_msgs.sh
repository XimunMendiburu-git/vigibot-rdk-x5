#!/bin/bash
# Restart cup_stereo_distance only when idle (pick up UI message text).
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
  approach|grasp|grasping|centering|yolo_seek|seek|move|closing|lift|found|stereo_ranging|starting_stereo|center)
    echo "ABORT: cup mid-action phase=$ph"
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

pkill -9 -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
export CUP_REQUIRE_MOUTH=1
export CUP_START_GEMINI_AT_BOOT=0
export CUP_FREEZE_FACE=1
export CUP_MJPEG_MAX_FPS="${CUP_MJPEG_MAX_FPS:-4}"
export CUP_LEFT_MAX_HZ="${CUP_LEFT_MAX_HZ:-4}"
: >/tmp/cup_stereo_distance.log
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo $! >/tmp/cup_stereo_distance.pid
echo "cup_pid=$!"
sleep 3
echo "=== STATUS ==="
curl -sS --max-time 3 http://127.0.0.1:8011/status
echo
