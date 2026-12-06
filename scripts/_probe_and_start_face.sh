#!/bin/bash
set +e
echo "=== camera ==="
ls -la /dev/video* 2>/dev/null || echo "no /dev/video*"
cat /run/vigi-camera.env 2>/dev/null || echo "no vigi-camera.env"
if [ -x /usr/local/vigiclient/vigi-detect-camera.sh ]; then
  bash /usr/local/vigiclient/vigi-detect-camera.sh 2>&1 | tail -40
fi
echo "=== dmesg sensors ==="
dmesg 2>/dev/null | grep -iE 'imx|sc230|sc132|mipi|csi|sensor' | tail -25
echo "=== media ==="
ls /sys/class/video4linux 2>/dev/null
echo "=== face launch args ==="
set +u
source /opt/ros/humble/setup.bash 2>/dev/null
source /opt/tros/humble/setup.bash
set -u
ros2 launch face_landmarks_detection body_det_face_landmarks_det.launch.py --show-args 2>&1 | head -60
echo "=== existing start scripts ==="
ls -la /home/sunrise/face_landmarks_run/ /tmp/*face* 2>/dev/null
find /home/sunrise -maxdepth 2 -iname '*face*start*' -o -iname '*start*face*' 2>/dev/null
echo "=== nginx/websocket ==="
systemctl status nginx --no-pager -l 2>&1 | head -15
ls /opt/tros/humble/lib/websocket/webservice/html/TogetheROS/index.html 2>/dev/null
