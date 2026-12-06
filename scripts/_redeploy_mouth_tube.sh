#!/usr/bin/env bash
set -euo pipefail
cd /home/sunrise
sed -i 's/\r$//' mouth_approach_ptp.py _start_mouth_tube_approach.sh airbot/driver.py \
  vigibot-airbot/scripts/mouth_approach_ptp.py \
  vigibot-airbot/scripts/airbot/driver.py \
  vigibot-airbot/scripts/_start_mouth_tube_approach.sh 2>/dev/null || true
cp -f mouth_approach_ptp.py vigibot-airbot/scripts/ 2>/dev/null || true
cp -f airbot/driver.py vigibot-airbot/scripts/airbot/ 2>/dev/null || true
cp -f airbot/driver.py /home/sunrise/airbot/ 2>/dev/null || true
# Free any stale mouth-tube / cup gRPC names by stopping controllers that share the arm.
pkill -9 -f 'mouth_approach_ptp.py' 2>/dev/null || true
pkill -9 -f 'cup_stereo_distance.py' 2>/dev/null || true
pkill -9 -f 'ee_teleop_bridge.py' 2>/dev/null || true
fuser -k 8013/tcp 2>/dev/null || true
sleep 1
rm -f /tmp/airbot_estop.flag
export AIRBOT_DRY_RUN="${AIRBOT_DRY_RUN:-0}"
bash /home/sunrise/_start_mouth_tube_approach.sh
sleep 6
curl -sS --max-time 2 http://127.0.0.1:8013/status; echo
grep -E 'AIRBOT ready|phase|PTP|DRY_RUN|connect' /tmp/mouth_approach_ptp.log | tail -25
ip -4 addr show usb0 | head -3
