#!/usr/bin/env bash
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
echo "=== all stereo topics ==="
timeout 10 ros2 topic list 2>/dev/null | grep -iE 'stereo|image|depth|visual|disp' || echo NONE
echo "=== node ==="
timeout 8 ros2 node list 2>/dev/null
echo "=== info visual ==="
timeout 8 ros2 topic info /StereoNetNode/compare_stereonet_visual 2>&1 | head
echo "=== info stereonet_visual ==="
timeout 8 ros2 topic info /StereoNetNode/stereonet_visual 2>&1 | head
echo "=== info rectified ==="
timeout 8 ros2 topic info /StereoNetNode/rectified_image 2>&1 | head
echo "=== cpu ==="
ps -o pid,pcpu,etime,args -C stereonet_model_node
ps -o pid,pcpu,etime,args -p "$(pgrep -n -f '/usr/local/vigiclient/vigi-encode-stereo ')"
