#!/bin/bash
set +e
sed -i 's/\r$//' /home/sunrise/mouth_open_alert.py \
  /home/sunrise/ui_restart_pipeline.sh \
  /home/sunrise/start_mouth_open_alert.sh \
  /home/sunrise/inject_mouth_overlay.sh 2>/dev/null
chmod +x /home/sunrise/ui_restart_pipeline.sh

# Restart mouth only (keep video if up) so /restart + overlay button appear
if [ -f /tmp/mouth_open_alert.pid ]; then
  kill "$(cat /tmp/mouth_open_alert.pid)" 2>/dev/null || true
fi
pgrep -f '^python3 /home/sunrise/mouth_open_alert.py' | while read -r p; do
  kill "$p" 2>/dev/null || true
done
rm -f /tmp/mouth_open_alert.pid
sleep 1
bash /home/sunrise/start_mouth_open_alert.sh
bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
sleep 2
echo "=== overlay button endpoints ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status | head -c 220; echo
curl -sS --max-time 2 http://127.0.0.1:8011/overlay.js | grep -o 'btn-restart\|Relancer\|/restart' | sort -u
ls -la /home/sunrise/ui_restart_pipeline.sh
echo "OK — hard refresh UI, bouton Relancer visible"
