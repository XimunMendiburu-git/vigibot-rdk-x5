#!/bin/bash
set -e
sed -i 's/\r$//' /home/sunrise/mouth_open_alert.py
for pid in $(pgrep -f '/home/sunrise/[m]outh_open_alert.py' || true); do
  kill "$pid" 2>/dev/null || true
done
fuser -k 8011/tcp 2>/dev/null || true
sleep 1
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export MOUTH_HANDOFF_MAX_S=180
export MOUTH_OPEN_THRESH=0.28
export MOUTH_CLOSE_THRESH=0.16
export MOUTH_OPEN_CONFIRM_N=3
nohup python3 /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo "mouth=$!"
sleep 2
sudo bash /home/sunrise/inject_mouth_overlay.sh
curl -s http://127.0.0.1:8011/status || true
echo
cat /tmp/cup_seek_status.json 2>/dev/null || true
echo
tail -n 20 /tmp/mouth_open_alert.log || true
