#!/usr/bin/env bash
python3 /home/sunrise/_fix_crlf.py >/dev/null
set +e
echo '=== which launch ==='
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null
set -u
echo ROS_DISTRO=$ROS_DISTRO
echo AMENT_PREFIX_PATH head:
echo "$AMENT_PREFIX_PATH" | tr ':' '\n' | head -10
ros2 pkg prefix orbbec_camera 2>&1 || true
ros2 pkg list 2>/dev/null | grep -i orbbec || true
ls /home/sunrise/ros2_ws/install 2>/dev/null | head
echo '=== lsusb ==='
lsusb | grep -i 2bc5 || lsusb
echo '=== try launch 20s ==='
timeout 20 ros2 launch orbbec_camera gemini_330_series.launch.py \
  enable_color:=true enable_depth:=true enable_ir:=false \
  enable_point_cloud:=false enable_colored_point_cloud:=false \
  log_level:=info 2>&1 | tee /tmp/gemini_direct_launch.log | tail -80
echo exit=$?
echo '=== after procs ==='
ps -ef | grep -i orbbec | grep -v grep || true
echo '=== script dry run ==='
bash -x /home/sunrise/start_gemini_cup_pipeline.sh > /tmp/gemini_xtrace.log 2>&1 &
GPID=$!
sleep 8
kill $GPID 2>/dev/null || true
tail -80 /tmp/gemini_xtrace.log || true
tail -40 /tmp/cup_stereo_pipeline.log || true
