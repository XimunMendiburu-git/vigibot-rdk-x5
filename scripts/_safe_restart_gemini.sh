#!/bin/bash
# Restart Orbbec Gemini publish path ONLY. Never touch usb0/networking/Face nginx.
set -u
export HOME=/home/sunrise

echo "=== safe gemini restart ==="
# Kill only orbbec camera launch children via pid patterns in their own process list,
# not via broad 'component_container' which can be shared.
if [ -f /tmp/cup_stereo_pipeline.pgid ]; then
  old=$(cat /tmp/cup_stereo_pipeline.pgid 2>/dev/null || true)
  if [ -n "${old:-}" ]; then
    kill -- -"$old" 2>/dev/null || true
  fi
fi
# Targeted: orbbec gemini launch only
pgrep -af 'ros2 launch orbbec_camera gemini' | awk '{print $1}' | while read -r p; do
  kill "$p" 2>/dev/null || true
done || true
sleep 2
rm -f /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid
nohup bash /home/sunrise/start_gemini_cup_pipeline.sh >/tmp/cup_stereo_pipeline.log 2>&1 &
echo "launcher_bg=$!"
sleep 12

set +u
source /opt/ros/humble/setup.bash 2>/dev/null || true
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
echo "=== color hz ==="
timeout 6 ros2 topic hz /camera/color/image_raw 2>/dev/null || echo STILL_NO_HZ
echo "=== usb0 ==="
ip -br addr show usb0 || true
echo "=== face ==="
curl -sS --max-time 2 -o /dev/null -w 'face:%{http_code}\n' http://127.0.0.1:8000/TogetheROS/ || true
echo DONE_GEMINI
