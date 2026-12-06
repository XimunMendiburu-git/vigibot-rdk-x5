#!/usr/bin/env bash
set +e
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

echo "=== dedupe mono2d (keep newest) ==="
# Keep highest PID mono2d binary + its ros2 wrapper; kill older duplicates
mapfile -t bins < <(pgrep -f '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' | sort -n)
echo "mono bins: ${bins[*]}"
if ((${#bins[@]} > 1)); then
  for ((i=0; i<${#bins[@]}-1; i++)); do
    echo "kill old mono ${bins[i]}"
    # also kill parent ros2 run if any
    ppid=$(ps -o ppid= -p "${bins[i]}" | tr -d ' ')
    kill "${bins[i]}" 2>/dev/null
    if [[ -n "$ppid" && "$ppid" != "1" ]]; then
      cmd=$(ps -o args= -p "$ppid" 2>/dev/null)
      if echo "$cmd" | grep -q mono2d_body; then kill "$ppid" 2>/dev/null; fi
    fi
  done
fi
sleep 1
pgrep -af mono2d_body | head -10

echo "=== orbbec/color ==="
timeout 8 ros2 topic hz /camera/color/image_raw 2>&1 | head -8
timeout 6 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -8
timeout 4 ros2 topic echo /hobot_face_landmarks_detection --once 2>&1 | head -40

echo "=== mouth now ==="
sleep 2
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
cat /tmp/cup_seek_status.json; echo
tail -5 /tmp/mouth_open_alert.log
