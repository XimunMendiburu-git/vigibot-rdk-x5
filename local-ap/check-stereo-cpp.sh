#!/usr/bin/env bash
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
echo "=== topic ==="
timeout 8 ros2 topic list 2>/dev/null | grep -E 'Stereo|image|stereo' || echo NO_TOPICS
echo "=== hz ==="
timeout 8 ros2 topic hz /StereoNetNode/compare_stereonet_visual 2>&1 | tail -8
echo "=== encoder ==="
ps -o pid,pcpu,pmem,etime,args -p "$(pgrep -n -f '/usr/local/vigiclient/vigi-encode-stereo ')" 2>/dev/null
echo "=== stereonet ==="
ps -o pid,pcpu,pmem,etime,args -C stereonet_model_node 2>/dev/null
echo "=== log size ==="
wc -l /tmp/vigi-stereo.log
echo "=== log new ==="
grep -E 'fps=|connected|error|Error|crash' /tmp/vigi-stereo.log | tail -10
