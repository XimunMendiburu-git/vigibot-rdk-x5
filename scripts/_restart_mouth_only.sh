#!/usr/bin/env bash
set -euo pipefail
cd /home/sunrise
sed -i 's/\r$//' mouth_approach_ptp.py
cp -f mouth_approach_ptp.py vigibot-airbot/scripts/ 2>/dev/null || true
pkill -9 -f mouth_approach_ptp.py 2>/dev/null || true
fuser -k 8013/tcp 2>/dev/null || true
sleep 1
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export AUTO_MODE=mouth_tube
export AIRBOT_ENABLE=1
export AIRBOT_DRY_RUN=0
export AIRBOT_FORCE_LIVE=1
export AIRBOT_HOST=192.168.25.201
export AIRBOT_PORT=50071
export AIRBOT_CLIENT_NAME="rdk-mouth-tube-$$"
export MOUTH_APPROACH_Z_M=0.20
export MOUTH_APPROACH_PTP_M=0.18
export MOUTH_APPROACH_HTTP_PORT=8013
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/scripts:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
: >/tmp/mouth_approach_ptp.log
nohup python3 /home/sunrise/mouth_approach_ptp.py >/tmp/mouth_approach_ptp.log 2>&1 &
echo $! >/tmp/mouth_approach_ptp.pid
sleep 4
curl -sS http://127.0.0.1:8013/status; echo
tail -5 /tmp/mouth_approach_ptp.log
ip -4 addr show usb0 | head -2