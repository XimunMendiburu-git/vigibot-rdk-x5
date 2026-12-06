#!/bin/bash
set +e
echo "=== quick i2c (buses 0-6, look for 0x30/0x10) ==="
for n in 0 2 3 4 5 6; do
  echo "-- bus $n --"
  i2cdetect -y "$n" 2>/dev/null | sed -n '1,9p'
done
echo "=== video nodes ==="
ls -la /dev/video* /dev/media* 2>/dev/null || echo "none yet"

echo "=== stop old stacks ==="
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null
pkill -9 -f 'stereonet_model|mipi_cam|start_stereo_cup|body_det_face_landmarks|face_landmarks_detection|mono2d_body|hobot_codec|websocket' 2>/dev/null
pkill -f './sbin/nginx -p' 2>/dev/null
rm -f /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid \
  /tmp/cup_seek_active.flag /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid \
  /tmp/face_landmarks_launch.pid
sleep 2

echo "=== start face landmarks ==="
bash /home/sunrise/start_face_landmarks.sh
sleep 3

echo "=== start mouth + cup seek ==="
export CUP_FORCE_DEMO=0
export CUP_ALLOW_DEMO_FALLBACK=1
bash /home/sunrise/start_mouth_open_alert.sh
bash /home/sunrise/start_cup_seek.sh
sleep 3

echo "=== status ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status
echo
echo "=== procs ==="
pgrep -af 'mouth_open_alert|cup_stereo_distance|mipi_cam|face_landmarks|nginx' | head -20 || true
echo "=== ports ==="
ss -ltn | grep -E ':8000|:8011' || true
echo "=== face topic (5s) ==="
set +u
source /opt/tros/humble/setup.bash >/dev/null 2>&1
set -u
timeout 6 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -8 || true
timeout 4 ros2 topic echo /hbmem_img --once 2>&1 | head -5 || echo "no hbmem_img yet"
