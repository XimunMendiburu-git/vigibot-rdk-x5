#!/usr/bin/env bash
set -eo pipefail
pkill -f '/home/sunrise/mouth_open_alert.py' || true
sleep 2
rm -f /tmp/mouth_open_alert.pid
bash /home/sunrise/start_mouth_open_alert.sh
sleep 2
echo "==== pid ===="
pgrep -af mouth_open_alert.py || true
echo "==== status ===="
curl -sS http://127.0.0.1:8011/status || true
echo
echo "==== overlay labels ===="
curl -sS http://127.0.0.1:8011/overlay.js | grep -E 'DETECTED|UNDETECTED' | head -5 || true
