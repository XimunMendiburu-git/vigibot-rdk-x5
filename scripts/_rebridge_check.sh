#!/usr/bin/env bash
set +e
python3 /home/sunrise/_fix_crlf.py >/dev/null
pkill -f '/home/sunrise/gemini_to_hbmem.py' || true
sleep 1
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export FACE_BRIDGE_FPS=12
nohup python3 /home/sunrise/gemini_to_hbmem.py >/tmp/gemini_to_hbmem.log 2>&1 &
echo bridge=$!
sleep 4
bash /home/sunrise/_check_fps.sh
