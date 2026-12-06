#!/bin/bash
# Restart Orbbec Gemini in background; do not touch usb0/Face nginx.
pkill -f orbbec_camera || true
sleep 2
rm -f /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid
nohup bash /home/sunrise/start_gemini_cup_pipeline.sh >/tmp/cup_stereo_pipeline.log 2>&1 &
echo "gemini_launcher=$!"
sleep 12
set +u
source /opt/ros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
timeout 6 ros2 topic hz /camera/color/image_raw || echo STILL_NO_HZ
echo "--- usb0 ---"
ip -br addr show usb0
echo "--- ports ---"
ss -ltn | grep 8000 || true
ss -ltn | grep 8011 || true
ss -ltn | grep 8012 || true
# Idle cup then retrigger mouth flag
CUP_PID=$(pgrep -n -f /home/sunrise/cup_stereo_distance.py || true)
echo "cup_pid=$CUP_PID"
rm -f /tmp/mouth_open_alert.flag /tmp/airbot_estop.flag
sleep 1
echo '{"src":"gemini_fix","ts":1}' >/tmp/mouth_open_alert.flag
sleep 14
echo "--- status ---"
cat /tmp/cup_seek_status.json
echo
echo "--- log ---"
tail -40 /tmp/cup_stereo_distance.log
echo DONE
