#!/bin/bash
set +e
export HOME=/home/sunrise
echo "==== $(date -Iseconds) fix :8014 ===="
echo "=== cup phase ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status 2>/dev/null | python3 -c 'import sys,json; d=json.load(sys.stdin); print("phase=",d.get("cup_phase"),"alert=",d.get("alert"),"msg=",d.get("cup_message"))' 2>/dev/null || true

echo "=== face procs ==="
pgrep -af 'face_landmarks_detection|mono2d_body|hobot_codec|gemini_bridge|nginx -p' | grep -v pgrep || echo none

# Start manual UI (cup may reclaim lease during approach — still required for Guide)
if [ -x /home/sunrise/start_airbot_manual_ui.sh ]; then
  bash /home/sunrise/start_airbot_manual_ui.sh
else
  echo "missing start_airbot_manual_ui.sh"
fi
sleep 3

UI=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8014/ || echo 000)
F8000=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8000/TogetheROS/ || echo 000)
F8011=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8011/ || echo 000)
F8012=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8012/ || echo 000)
echo "HTTP face=$F8000 mouth=$F8011 cup=$F8012 ui=$UI"
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
ip -br addr show usb0
pgrep -af 'airbot_manual_ui' | grep -v pgrep || echo 'manual_ui NOT running'
tail -15 /tmp/airbot_manual_ui.log 2>/dev/null || true
echo "==== done ===="
