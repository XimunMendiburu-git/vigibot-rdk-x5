#!/usr/bin/env bash
# Board-side: normalize CR + launch mouth tube approach.
set -euo pipefail
cd /home/sunrise
for f in \
  mouth_approach_ptp.py \
  _start_mouth_tube_approach.sh \
  _stop_mouth_tube_approach.sh \
  _verify_mouth_tube.sh \
  airbot/driver.py \
  airbot/visual_servo.py \
  airbot/safety.py \
  vigibot-airbot/scripts/mouth_approach_ptp.py \
  vigibot-airbot/scripts/airbot/driver.py \
  vigibot-airbot/scripts/_start_mouth_tube_approach.sh \
  vigibot-airbot/scripts/_stop_mouth_tube_approach.sh \
  vigibot-airbot/scripts/_verify_mouth_tube.sh
do
  [[ -f "$f" ]] && sed -i 's/\r$//' "$f" || true
done
chmod +x _start_mouth_tube_approach.sh _stop_mouth_tube_approach.sh _verify_mouth_tube.sh
chmod +x mouth_approach_ptp.py || true
# Keep USB net — only print ip
echo "=== usb0 before start ==="
ip -4 addr show usb0 2>/dev/null | head -4 || true
bash /home/sunrise/_start_mouth_tube_approach.sh
echo "=== usb0 after start ==="
ip -4 addr show usb0 2>/dev/null | head -4 || true
bash /home/sunrise/_verify_mouth_tube.sh
