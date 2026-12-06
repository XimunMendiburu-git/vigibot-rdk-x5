#!/usr/bin/env bash
set +e
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

echo "=== procs ==="
pgrep -af 'orbbec_camera|component_container|gemini_bridge|cup_stereo_distance|mouth_open_alert|airbot_manual_ui|face_landmarks_detection|mono2d_body' | head -25

echo "=== hz ==="
timeout 5 ros2 topic hz /camera/color/image_raw 2>&1 | head -5
timeout 5 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -5

echo "=== status ==="
cat /tmp/cup_seek_status.json; echo
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
curl -s --max-time 2 http://127.0.0.1:8014/api/status > /tmp/_ui.json
python3 -c 'import json;s=json.load(open("/tmp/_ui.json")).get("status",{});print("UI connected=",s.get("connected"),"armed=",s.get("armed"),"estop=",s.get("estop"));print("cam=",s.get("cam_extrinsic"));print("tcp=",s.get("tcp"))'

echo "=== flags ==="
ls /tmp/airbot_estop.flag /tmp/face_bpu_pause.flag 2>&1 || echo flags_clear

echo "=== ports/usb0/airbot ==="
ss -ltn | grep -E '8000|8011|8012|8014'
ip -br addr show usb0
ping -c 1 -W 1 192.168.25.201 | tail -2

echo "=== cam_tcp assert ==="
python3 - <<'PY'
from airbot.cam_tcp import CamTcpExtrinsic
e=CamTcpExtrinsic.from_env()
print(e.describe())
d=e.cam_to_base([0,0,0.01],(0,0,0,1))
assert abs(d[0]-0.01)<1e-9
print('R_tcp_cam OK')
PY
