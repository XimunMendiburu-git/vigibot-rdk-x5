#!/usr/bin/env bash
# Hard recover Face + mouth + cup after a stuck YOLO handoff / frozen UI.
set -euo pipefail

echo "[recover] kill stacks"
for pat in \
  'cup_stereo_distance.py' \
  'mouth_open_alert.py' \
  'gemini_bridge_960.py' \
  'mono2d_watchdog' \
  '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' \
  '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' \
  'hobot_codec_republish' \
  '/opt/tros/humble/lib/websocket/websocket' \
  'ros2 launch websocket' \
  'ros2 launch hobot_codec' \
  'ros2 run mono2d_body' \
  'ros2 run face_landmarks' \
  'body_det_face_landmarks'
do
  for pid in $(pgrep -f "$pat" || true); do
    kill "$pid" 2>/dev/null || true
  done
done
fuser -k 8000/tcp 8011/tcp 8012/tcp 2>/dev/null || true
for pid in $(pgrep -f './sbin/nginx -p' || true); do
  kill "$pid" 2>/dev/null || true
done
rm -f /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag
sleep 2

# Keep Orbbec if alive; otherwise user must relaunch gemini.
if ! pgrep -f 'component_container.*camera_container' >/dev/null; then
  echo "[recover] WARN: Orbbec camera_container missing — start Gemini first"
fi

echo "[recover] start face pipeline"
bash /home/sunrise/start_face_landmarks_gemini.sh
echo "[recover] inject overlay"
sudo bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
echo "[recover] done"
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
cat /tmp/cup_seek_status.json; echo
