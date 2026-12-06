#!/usr/bin/env bash
set +e
source /opt/ros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null
source /opt/tros/humble/setup.bash 2>/dev/null

echo "=== echo once color ==="
timeout 5 ros2 topic echo /camera/color/image_raw --once 2>&1 | head -15
echo "=== echo once depth ==="
timeout 5 ros2 topic echo /camera/depth/image_raw --once 2>&1 | head -10
echo "=== echo once /image ==="
timeout 5 ros2 topic echo /image --once 2>&1 | head -10
echo "=== bw color ==="
timeout 5 ros2 topic bw /camera/color/image_raw 2>&1 | head -8
echo "=== face procs ==="
pgrep -af 'face_landmarks|mono2d_body|mipi_cam|hobot_codec|uvc_cam|gemini_bridge' | head -20
echo "=== orbbec procs ==="
pgrep -af 'orbbec|component_container' | head -10
echo "=== pipe log ==="
tail -15 /tmp/cup_stereo_pipeline.log
echo "=== UI ==="
curl -sS --max-time 3 http://127.0.0.1:8014/api/status > /tmp/_ui.json
python3 -c 'import json;s=json.load(open("/tmp/_ui.json")).get("status",{});print({k:s.get(k) for k in ["armed","connected","estop","cam_mode","cam_extrinsic","error","tcp","position","orientation","joints"]})'
echo "=== mouth ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
echo "=== cup ==="
cat /tmp/cup_seek_status.json; echo
echo "=== ports ==="
ss -ltn | grep -E '8000|8011|8012|8014'
ip -br addr show usb0
