#!/bin/bash
set -e
sed -i 's/\r$//' /home/sunrise/cup_stereo_distance.py
# End any active seek cleanly
rm -f /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag
for pid in $(pgrep -f '/home/sunrise/[c]up_stereo_distance.py' || true); do
  kill "$pid" 2>/dev/null || true
done
fuser -k 8012/tcp 2>/dev/null || true
sleep 2
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export CUP_SEEK_TIMEOUT_S=120
export CUP_MJPEG_MAX_FPS=12
export CUP_LEFT_MAX_HZ=10
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo "cup=$!"
sleep 3
curl -s http://127.0.0.1:8012/api/control; echo
tail -n 15 /tmp/cup_stereo_distance.log
