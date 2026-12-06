#!/bin/bash
set +e
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp

pkill -9 -f 'mipi_cam|face_landmarks|mono2d|hobot_codec|websocket|nginx -p' 2>/dev/null
sleep 2
echo sunrise | sudo -S systemctl restart cam-service
sleep 3

CFG=/opt/tros/humble/lib/mipi_cam/config
echo "=== sensor strings in mipi_cam ==="
strings /opt/tros/humble/lib/mipi_cam/mipi_cam 2>/dev/null | grep -iE 'SC230|F37|GC46|IMX|SC132|device' | sort -u | head -40
ls "$CFG"

try_dev() {
  local dev="$1"
  local fps="$2"
  local w="$3"
  local h="$4"
  echo
  echo "======== TRY device=$dev fps=$fps ${w}x${h} ========"
  pkill -9 -f '/opt/tros/humble/lib/mipi_cam/mipi_cam' 2>/dev/null
  sleep 1
  timeout 15 ros2 run mipi_cam mipi_cam --ros-args --log-level info \
    -p device:=$dev \
    -p video_device:=$dev \
    -p out_format:=nv12 \
    -p image_width:=$w \
    -p image_height:=$h \
    -p framerate:=$fps \
    -p io_method:=shared_mem \
    -p channel:=0 \
    -p config_path:=$CFG \
    -p camera_calibration_file_path:=$CFG/${dev}_calibration.yaml \
    2>&1 | tee /tmp/mipi_try_${dev}_${fps}.log | tail -40
  echo "--- dmesg ---"
  dmesg | grep -iE 'sc230|f37|gc46|imx|sensor|mipi|i2c|err|fail' | tail -20
}

# Common combos for this board
try_dev F37 30 1920 1080
try_dev F37 30 960 544
try_dev SC230AI 30 1920 1080
try_dev SC230ai 30 1920 1080
try_dev SC230AI 30 960 544
try_dev GC4663 30 1920 1080
try_dev IMX219 30 1920 1080
try_dev default 30 960 544

echo
echo "=== also try face launch with device SC230AI fps 30 ==="
pkill -9 -f 'mipi_cam|face_landmarks|mono2d|hobot_codec|websocket|nginx -p' 2>/dev/null
sleep 2
cd /home/sunrise/face_landmarks_run
nohup ros2 launch face_landmarks_detection body_det_face_landmarks_det.launch.py \
  device:=SC230AI \
  mipi_video_device:=SC230AI \
  mipi_image_width:=960 \
  mipi_image_height:=544 \
  mipi_image_framerate:=30.0 \
  >/tmp/face_sc230.log 2>&1 &
echo $! >/tmp/face_landmarks_launch.pid
sleep 12
grep -E 'mipi_cam|cap capture|device|using mipi|died|hbmem|ERROR|host' /tmp/face_sc230.log | head -50
pgrep -af mipi_cam | head
timeout 6 ros2 topic info /hbmem_img 2>&1 | head -10
