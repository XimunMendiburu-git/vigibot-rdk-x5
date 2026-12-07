#!/usr/bin/env bash
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
if [[ -f /tmp/fastdds_udp_orbbec.xml ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
fi

echo "=== WS ==="
pgrep -af 'websocket_only_show_image' || true
echo "=== speeds ==="
PID=$(cat /tmp/cup_stereo_distance.pid)
tr '\0' '\n' </proc/$PID/environ | grep -E 'AIRBOT_(SERVO_MAX|FOLLOW_MAX|CART_MAX|HOME_|GRIPPER_SPEED|CENTER_MAX|GRASP_CHUNK|GRASP_PUSH_M=)' | sort
echo "=== mouth ==="
curl -s --max-time 2 http://127.0.0.1:8011/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print({k:d.get(k) for k in ("hold_s","open_thresh","state","ratio","cup_phase")})'
echo "=== orbbec ==="
pgrep -af 'orbbec|component_container' | head -5 || true
echo "=== cup log ==="
grep -E 'max_vel0|Play-safe|limits|named_pose|arm ' /tmp/cup_stereo_distance.log | tail -15 || true
echo "=== landmarks echo ==="
timeout 10 ros2 topic echo /hobot_face_landmarks_detection --once 2>&1 | head -50 || true
echo "=== landmarks hz ==="
timeout 8 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -10 || true
echo "VERIFY_DONE"
