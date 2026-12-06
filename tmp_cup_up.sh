#!/bin/bash
set +e
export HOME=/home/sunrise
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1
export CUP_FREEZE_FACE=1 CUP_REQUIRE_MOUTH=1 CUP_LEFT_MAX_HZ=4 CUP_MJPEG_MAX_FPS=4
pkill -9 -f cup_stereo_distance.py 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid
sleep 1
bash /home/sunrise/start_cup_seek.sh
sleep 4
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:$p/")
  echo ":$p -> $code"
done
pgrep -af 'cup_stereo_distance|mouth_open_alert|airbot_manual_ui|gemini_bridge' | grep -v pgrep
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
tail -5 /tmp/cup_stereo_distance.log
