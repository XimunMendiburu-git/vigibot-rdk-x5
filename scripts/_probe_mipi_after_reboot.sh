#!/bin/bash
set +e
echo "=== uptime ==="
uptime
echo "=== dmesg sensor/mipi early ==="
dmesg | grep -iE 'sc230|sc132|imx|f37|gc46|sensor|mipi|csi|vin |i2c' | tail -60

echo "=== clear and start face alone ==="
pkill -9 -f 'face_landmarks|mipi_cam|mono2d|hobot_codec|websocket|nginx -p' 2>/dev/null
sleep 2
dmesg -C 2>/dev/null || echo sunrise | sudo -S dmesg -C

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
cd /home/sunrise/face_landmarks_run || mkdir -p /home/sunrise/face_landmarks_run && cd /home/sunrise/face_landmarks_run
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp

# Try mipi_cam node alone with info log first
timeout 12 ros2 run mipi_cam mipi_cam --ros-args --log-level info \
  -p out_format:=nv12 -p image_width:=960 -p image_height:=544 -p io_method:=shared_mem \
  -p video_device:=default -p camera_calibration_file_path:=/opt/tros/humble/lib/mipi_cam/config/ \
  2>&1 | tee /tmp/mipi_alone.log | tail -80

echo "=== dmesg after mipi alone ==="
dmesg | tail -80

echo "=== i2c after open attempt ==="
for n in 0 2 3 4 5 6; do
  echo "----- bus $n -----"
  echo sunrise | sudo -S i2cdetect -y "$n" 2>/dev/null | head -9
done

echo "=== find sensor samples ==="
find /opt /app /home/sunrise -iname '*sc230*' 2>/dev/null | head -40
ls /opt/tros/humble/lib/mipi_cam/config/
echo "=== launch params show-args camera ==="
ros2 launch face_landmarks_detection body_det_face_landmarks_det.launch.py --show-args 2>&1 | head -80
