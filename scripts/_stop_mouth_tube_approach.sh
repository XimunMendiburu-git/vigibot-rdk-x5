#!/usr/bin/env bash
# Stop mouth-tube autonomous approach (keeps Face/Gemini/usb0 unless STOP_ALL=1).
set -euo pipefail
export HOME=/home/sunrise

echo "=== stop mouth_approach_ptp ==="
pkill -9 -f 'mouth_approach_ptp.py' 2>/dev/null || true
fuser -k 8013/tcp 2>/dev/null || true
rm -f /tmp/mouth_approach_ptp.pid
touch /tmp/airbot_estop.flag 2>/dev/null || true

if [[ "${STOP_ALL:-0}" == "1" ]]; then
  echo "=== STOP_ALL: also stop cup/face/gemini (usb0 untouched) ==="
  pkill -9 -f 'cup_stereo_distance.py' 2>/dev/null || true
  pkill -9 -f 'mouth_open_alert.py' 2>/dev/null || true
  fuser -k 8011/tcp 2>/dev/null || true
  fuser -k 8012/tcp 2>/dev/null || true
fi

echo "stopped. status file left at /tmp/mouth_approach_status.json"
cat /tmp/mouth_approach_status.json 2>/dev/null || true
echo
pgrep -af 'mouth_approach_ptp' | grep -v bash || echo "mouth_approach: down"
