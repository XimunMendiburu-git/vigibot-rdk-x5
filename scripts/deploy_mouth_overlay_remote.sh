#!/usr/bin/env bash
set -eo pipefail
chmod +x /home/sunrise/mouth_open_alert.py /home/sunrise/start_mouth_open_alert.sh /home/sunrise/inject_mouth_overlay.sh

# Stop previous instance
if [ -f /tmp/mouth_open_alert.pid ]; then
  OLD=$(cat /tmp/mouth_open_alert.pid || true)
  if [ -n "$OLD" ]; then
    kill "$OLD" 2>/dev/null || true
    sleep 1
    kill -9 "$OLD" 2>/dev/null || true
  fi
fi
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
sleep 1
rm -f /tmp/mouth_open_alert.pid

bash /home/sunrise/start_mouth_open_alert.sh
sleep 2

echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh

echo "==== status ===="
curl -sS http://127.0.0.1:8011/status || echo "status curl failed"
echo
echo "==== listen ===="
ss -tlnp | grep 8011 || true
echo "==== log ===="
tail -10 /tmp/mouth_open_alert.log || true
echo "==== inject marker ===="
grep -n mouth-open-overlay /opt/tros/humble/lib/websocket/webservice/html/TogetheROS/index.html | head -5 || true
echo "==== pgrep ===="
pgrep -af mouth_open_alert || true
