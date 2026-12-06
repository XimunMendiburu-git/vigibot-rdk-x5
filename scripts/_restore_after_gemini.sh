#!/bin/bash
set +e
# Ensure gemini not left running
pgrep -af 'orbbec_camera|gemini_330' | awk '{print $1}' | while read -r p; do
  kill -9 "$p" 2>/dev/null || true
done
sleep 1

if ! pgrep -f face_landmarks_detection >/dev/null; then
  bash /home/sunrise/start_face_landmarks.sh
  sleep 5
fi

# Restart mouth + cup with Gemini defaults
if [ -f /tmp/mouth_open_alert.pid ]; then kill "$(cat /tmp/mouth_open_alert.pid)" 2>/dev/null || true; fi
if [ -f /tmp/cup_stereo_distance.pid ]; then kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true; fi
pgrep -f '^python3 /home/sunrise/mouth_open_alert.py' | while read -r p; do kill "$p" 2>/dev/null || true; done
pgrep -f '^python3 /home/sunrise/cup_stereo_distance.py' | while read -r p; do kill "$p" 2>/dev/null || true; done
rm -f /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag
sleep 1
bash /home/sunrise/start_mouth_open_alert.sh
echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
bash /home/sunrise/start_cup_seek.sh
sleep 2
echo "=== status ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
tail -n 4 /tmp/cup_stereo_distance.log | grep -E 'Gemini|ready' || tail -n 4 /tmp/cup_stereo_distance.log
echo "Gemini ready. Use Relancer then bouche >=3s."
