#!/bin/bash
set +e
set +u
source /opt/ros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash
set -u
echo "=== pkg ==="
ros2 pkg prefix orbbec_camera
ls /home/sunrise/ros2_ws/install/orbbec_camera/share/orbbec_camera/launch | head
echo "=== lsusb ==="
lsusb | grep -i orbbec
echo "=== list devices ==="
timeout 20 ros2 run orbbec_camera list_devices_node 2>&1 | tail -n 40
echo "=== launch 20s ==="
timeout 25 ros2 launch orbbec_camera gemini_330_series.launch.py \
  enable_color:=true enable_depth:=true enable_ir:=false \
  enable_point_cloud:=false log_level:=warn 2>&1 | tee /tmp/gemini_launch_test.log | tail -n 50
echo "=== topics during? ==="
# relaunch briefly in bg for topic check
timeout 18 bash -c '
  set +u
  source /opt/ros/humble/setup.bash
  source /home/sunrise/ros2_ws/install/setup.bash
  set -u
  ros2 launch orbbec_camera gemini_330_series.launch.py enable_point_cloud:=false log_level:=warn >/tmp/gemini_bg.log 2>&1 &
  LP=$!
  sleep 12
  ros2 topic list 2>/dev/null | grep -iE "camera/(color|depth)" || true
  timeout 5 ros2 topic hz /camera/depth/image_raw 2>&1 | head -6
  timeout 5 ros2 topic hz /camera/color/image_raw 2>&1 | head -6
  kill $LP 2>/dev/null
  wait $LP 2>/dev/null
'
echo "=== done ==="
