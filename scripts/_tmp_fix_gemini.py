from pathlib import Path
Path("/tmp/fix_gemini.sh").write_text("""#!/bin/bash
set -e
# Restart Orbbec Gemini color/depth without touching usb0 / Face :8000 nginx
pkill -f 'orbbec_camera gemini' || true
pkill -f 'component_container' || true
sleep 2
bash /home/sunrise/start_gemini_cup_pipeline.sh
sleep 8
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
timeout 5 ros2 topic hz /camera/color/image_raw || echo STILL_NO_HZ
ip -br addr show usb0
ss -ltn | grep 8000 || true
# retrigger seek
rm -f /tmp/mouth_open_alert.flag
sleep 0.5
echo '{"src":"gemini_fix","ts":1}' > /tmp/mouth_open_alert.flag
sleep 12
cat /tmp/cup_seek_status.json
echo
tail -30 /tmp/cup_stereo_distance.log
""")
print("ok")