#!/bin/bash
set +e
echo "=== gpio 428/429 ==="
for g in 428 429; do
  d=/sys/class/gpio/gpio$g
  if [ -d "$d" ]; then
    echo "gpio$g direction=$(cat $d/direction) value=$(cat $d/value) active_low=$(cat $d/active_low 2>/dev/null)"
  fi
done

# Try assert both as outputs high then low then high (camera enable patterns vary)
echo "=== toggle camera-ish gpios ==="
for g in 428 429; do
  d=/sys/class/gpio/gpio$g
  [ -d "$d" ] || continue
  echo sunrise | sudo -S bash -c "echo out > $d/direction; echo 1 > $d/value"
done
sleep 1
echo "i2c-6 after HIGH:"
echo sunrise | sudo -S i2cdetect -y 6 2>/dev/null | head -9
echo "i2c-4 after HIGH:"
echo sunrise | sudo -S i2cdetect -y 4 2>/dev/null | head -9

for g in 428 429; do
  d=/sys/class/gpio/gpio$g
  [ -d "$d" ] || continue
  echo sunrise | sudo -S bash -c "echo 0 > $d/value"
done
sleep 1
echo "i2c-6 after LOW:"
echo sunrise | sudo -S i2cdetect -y 6 2>/dev/null | head -9

# restore high
for g in 428 429; do
  d=/sys/class/gpio/gpio$g
  [ -d "$d" ] || continue
  echo sunrise | sudo -S bash -c "echo 1 > $d/value"
done
sleep 1

echo "=== try vigi encode open if present ==="
if [ -x /usr/local/vigiclient/vigi-encode-x264 ]; then
  timeout 8 /usr/local/vigiclient/vigi-encode-x264 2>&1 | head -40
elif [ -x /usr/local/vigiclient/vigi-detect-camera.sh ]; then
  bash /usr/local/vigiclient/vigi-detect-camera.sh 2>&1 | tail -40
  cat /run/vigi-camera.env 2>/dev/null
fi

echo "=== reload hobot sensor modules (careful) ==="
echo sunrise | sudo -S systemctl stop cam-service
sleep 1
# do NOT rmmod heavily dependent stack if busy; just restart service
echo sunrise | sudo -S systemctl start cam-service
sleep 3

echo "=== final i2c 4/6 ==="
echo sunrise | sudo -S i2cdetect -y 4 2>/dev/null | head -9
echo sunrise | sudo -S i2cdetect -y 6 2>/dev/null | head -9

echo "=== kill leftovers; start face @30fps then mouth+cup ==="
pkill -9 -f 'face_landmarks|mipi_cam|mono2d|hobot_codec|websocket|nginx -p|mouth_open_alert|cup_stereo|orbbec_camera' 2>/dev/null
sleep 2

# Patch start script framerate to 30 for SC230AI compatibility (local copy used)
sed -i 's/mipi_image_framerate:=15.0/mipi_image_framerate:=30.0/' /home/sunrise/start_face_landmarks.sh

bash /home/sunrise/start_face_landmarks.sh
sleep 6
# Even if mipi dead, start mouth+cup
export CUP_FORCE_DEMO=0
export CUP_ALLOW_DEMO_FALLBACK=0
bash /home/sunrise/start_mouth_open_alert.sh
echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
bash /home/sunrise/start_cup_seek.sh
sleep 4

echo "=== VERIFY ==="
ss -ltn | grep -E ':8000|:8011|:8012' || true
pgrep -af 'mipi_cam|face_landmarks_detection|mouth_open_alert|cup_stereo|orbbec' | head -20 || true
set +u
source /opt/tros/humble/setup.bash >/dev/null 2>&1
set -u
timeout 5 ros2 topic info /hbmem_img 2>&1 | head -10
grep -E 'cap capture|mipinode|died|using mipi' /tmp/face_landmarks_launch.log | tail -10
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
curl -sS --max-time 2 http://127.0.0.1:8012/status 2>/dev/null; echo
tail -n 6 /tmp/cup_stereo_distance.log 2>/dev/null
