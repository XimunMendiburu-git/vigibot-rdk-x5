#!/usr/bin/env bash
set -e
echo '=== procs ==='
ps -ef | grep -E 'orbbec|gemini_330|component_container|cup_stereo' | grep -v grep || true
echo '=== pgid/lock ==='
ls -la /tmp/cup_stereo_pipeline.* 2>/dev/null || true
echo '=== gemini log ==='
tail -60 /tmp/cup_stereo_pipeline.log 2>/dev/null || echo 'no gemini log'
echo '=== cup log ==='
tail -40 /tmp/cup_stereo_distance.log 2>/dev/null || true
set +u
source /opt/ros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
echo '=== topic list ==='
timeout 8 ros2 topic list 2>/dev/null | grep camera || true
echo '=== color hz ==='
timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | head -20 || true
echo '=== mjpeg bytes ==='
timeout 5 curl -s http://127.0.0.1:8012/stream.mjpg | wc -c
echo '=== status ==='
cat /tmp/cup_seek_status.json 2>/dev/null || true
echo
# If gemini not running, start it manually and wait
if ! pgrep -af orbbec_camera >/dev/null 2>&1; then
  echo '=== manual gemini start ==='
  bash /home/sunrise/start_gemini_cup_pipeline.sh >/tmp/manual_gemini_start.log 2>&1 &
  sleep 15
  tail -40 /tmp/cup_stereo_pipeline.log 2>/dev/null || true
  tail -20 /tmp/manual_gemini_start.log 2>/dev/null || true
  timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | head -20 || true
  timeout 5 curl -s http://127.0.0.1:8012/stream.mjpg | wc -c
  ps -ef | grep -E 'orbbec|cup_stereo' | grep -v grep || true
fi
