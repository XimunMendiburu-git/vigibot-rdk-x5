#!/usr/bin/env bash
# Restore: mouth-open → YOLO cup → Gemini depth. Probe CSI for Face Landmarks.
set -euo pipefail
python3 /home/sunrise/_fix_crlf.py >/dev/null

echo '=== I2C SC230AI probe ==='
i2cdetect -y 6 || true
i2cdetect -y 4 || true

echo '=== reset cup to mouth-gated idle ==='
pkill -f '/home/sunrise/cup_stereo_distance.py' || true
sleep 1
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null || true
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export CUP_REQUIRE_MOUTH=1
export CUP_START_GEMINI_AT_BOOT=1
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo cup_pid=$!

echo '=== mouth alert ==='
pkill -f '/home/sunrise/mouth_open_alert.py' || true
sleep 1
nohup python3 /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo mouth_pid=$!

echo '=== face landmarks ==='
if pgrep -af 'face_landmarks_detection' >/dev/null 2>&1; then
  echo 'face already running'
else
  if [[ -x /home/sunrise/start_face_landmarks.sh ]]; then
    nohup bash /home/sunrise/start_face_landmarks.sh >/tmp/face_landmarks_launch.log 2>&1 &
    echo face_start_pid=$!
  else
    echo 'missing start_face_landmarks.sh'
  fi
fi

sleep 8
echo '=== status ==='
echo -n 'mouth: '; curl -s --max-time 2 http://127.0.0.1:8011/status || echo fail
echo
echo -n 'cup: '; cat /tmp/cup_seek_status.json 2>/dev/null || echo none
echo
ps -ef | grep -E 'mipi_cam|face_land|mouth_open|cup_stereo|orbbec_camera' | grep -v grep || true
echo '=== mipi log snippet ==='
grep -E 'mipi_cam|capture init|hbmem' /tmp/face_landmarks_launch.log 2>/dev/null | tail -20 || true
