#!/bin/bash
set +e
echo "=== stop stacks ==="
# pidfiles first
for f in /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid /tmp/face_landmarks_launch.pid; do
  if [ -f "$f" ]; then kill "$(cat "$f")" 2>/dev/null || true; rm -f "$f"; fi
done
pgrep -f '^python3 /home/sunrise/mouth_open_alert.py' | while read -r p; do kill "$p" 2>/dev/null || true; done
pgrep -f '^python3 /home/sunrise/cup_stereo_distance.py' | while read -r p; do kill "$p" 2>/dev/null || true; done
pgrep -af 'orbbec_camera|gemini_330|start_gemini' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af 'stereonet_model|mipi_cam_dual|start_stereo_cup' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af 'face_landmarks_detection|mono2d_body|hobot_codec|ros2 launch face_landmarks' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af '/opt/tros/humble/lib/websocket/websocket' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af 'sbin/nginx -p' | awk '{print $1}' | while read -r p; do kill "$p" 2>/dev/null || true; done
pgrep -af '/opt/tros/humble/lib/mipi_cam/mipi_cam' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
rm -f /tmp/cup_seek_active.flag /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid /tmp/cup_seek_status.json
sleep 2

echo "=== face landmarks ==="
bash /home/sunrise/start_face_landmarks.sh
sleep 4

echo "=== mouth + cup ==="
export CUP_FORCE_DEMO=0
export CUP_ALLOW_DEMO_FALLBACK=0
bash /home/sunrise/start_mouth_open_alert.sh
echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
bash /home/sunrise/start_cup_seek.sh
sleep 3

echo "=== verify ==="
ss -ltn | grep -E ':8000|:8011|:8012' || true
pgrep -af 'mipi_cam|face_landmarks_detection|mouth_open_alert|cup_stereo' | head -12
set +u
source /opt/tros/humble/setup.bash >/dev/null 2>&1
set -u
timeout 6 ros2 topic hz /hbmem_img 2>&1 | head -6
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
tail -n 3 /tmp/cup_stereo_distance.log | grep ready || true
