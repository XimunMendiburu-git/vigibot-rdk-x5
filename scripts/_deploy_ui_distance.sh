#!/bin/bash
set +e
sed -i 's/\r$//' /home/sunrise/mouth_open_alert.py \
  /home/sunrise/cup_stereo_distance.py \
  /home/sunrise/inject_mouth_overlay.sh \
  /home/sunrise/start_cup_seek.sh 2>/dev/null
chmod +x /home/sunrise/inject_mouth_overlay.sh

# Restart mouth + cup via pidfiles
for f in /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid; do
  if [ -f "$f" ]; then kill "$(cat "$f")" 2>/dev/null || true; rm -f "$f"; fi
done
pgrep -f '^python3 /home/sunrise/mouth_open_alert.py' | while read -r p; do kill "$p" 2>/dev/null || true; done
pgrep -f '^python3 /home/sunrise/cup_stereo_distance.py' | while read -r p; do kill "$p" 2>/dev/null || true; done
sleep 1

export CUP_SCORE_TH=0.18
export CUP_CONFIRM_N=1
export CUP_INFER_EVERY=1
export CUP_ALLOW_DEMO_FALLBACK=0
export CUP_FORCE_DEMO=0
bash /home/sunrise/start_mouth_open_alert.sh
bash /home/sunrise/inject_mouth_overlay.sh
bash /home/sunrise/start_cup_seek.sh
sleep 2
echo "=== status ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
echo "=== overlay markers ==="
curl -sS --max-time 2 'http://127.0.0.1:8011/overlay.js' | grep -oE 'BOUCHE OUVERTE|mouth-yolo-panel|DISTANCE|Relancer' | sort -u
grep -n 'overlay.js' /opt/tros/humble/lib/websocket/webservice/html/TogetheROS/index.html | head -3
echo "OK — hard refresh http://BOARD:8000/TogetheROS/"
