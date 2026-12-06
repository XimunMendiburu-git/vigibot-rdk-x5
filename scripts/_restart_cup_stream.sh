#!/usr/bin/env bash
set -euo pipefail
python3 /home/sunrise/_fix_crlf.py >/dev/null
pkill -f '/home/sunrise/cup_stereo_distance.py' || true
sleep 1
# keep gemini running
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null || true
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
# avoid double-start of gemini if already up
# Scenario: mouth → YOLO cup → Gemini depth. Keep gemini warm if already up.
export CUP_START_GEMINI_AT_BOOT=0
export CUP_REQUIRE_MOUTH=1
if ! pgrep -af orbbec_camera >/dev/null 2>&1; then
  export CUP_START_GEMINI_AT_BOOT=1
fi
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo cup_pid=$!
# restart mouth for new overlay
pkill -f '/home/sunrise/mouth_open_alert.py' || true
sleep 1
nohup python3 /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo mouth_pid=$!
sleep 5
curl --max-time 2 -s http://127.0.0.1:8012/ | head -c 200
echo
curl --max-time 3 -s http://127.0.0.1:8012/snapshot.jpg -o /tmp/snap.jpg
ls -la /tmp/snap.jpg
curl --max-time 2 -s 'http://127.0.0.1:8012/api/control'
echo
pgrep -af 'cup_stereo|mouth_open|orbbec_camera|component_container' | grep -v grep || true
