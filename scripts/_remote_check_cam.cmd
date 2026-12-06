#!/bin/bash
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
timeout 4 ros2 topic hz /camera/color/image_raw || echo NO_HZ
echo ---
tr "\0" "\n" < /proc/432742/environ | grep -E "^(CUP_|AIRBOT_)" | sort
echo ---
cat /tmp/cup_seek_status.json
echo ---
tail -15 /tmp/cup_stereo_distance.log
