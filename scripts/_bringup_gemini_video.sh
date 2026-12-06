#!/usr/bin/env bash
set -euo pipefail

python3 /home/sunrise/_fix_crlf.py >/dev/null

pkill -f '/home/sunrise/cup_stereo_distance.py' || true
sleep 1
pkill -f orbbec_camera || true
pkill -f 'gemini_330_series' || true
pkill -f component_container || true
rm -f /tmp/cup_stereo_pipeline.pgid /tmp/cup_stereo_pipeline.lock
sleep 2

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null || true
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u

echo "[bringup] starting gemini pipeline"
nohup bash /home/sunrise/start_gemini_cup_pipeline.sh >/tmp/manual_gemini_start.log 2>&1 &
sleep 15

echo "[bringup] starting cup"
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo "cup_pid=$!"
sleep 8

echo '=== procs ==='
ps -ef | grep -E 'orbbec_camera|cup_stereo_distance|component_container' | grep -v grep || true
echo '=== gemini log ==='
tail -40 /tmp/cup_stereo_pipeline.log || true
echo '=== cup log ==='
tail -20 /tmp/cup_stereo_distance.log || true
echo '=== color hz ==='
timeout 8 ros2 topic hz /camera/color/image_raw || true
echo '=== mjpeg bytes ==='
timeout 5 curl -s http://127.0.0.1:8012/stream.mjpg | wc -c
echo '=== status ==='
cat /tmp/cup_seek_status.json || true
echo
