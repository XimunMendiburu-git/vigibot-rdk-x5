#!/usr/bin/env bash
set +e
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

echo "=== face procs ==="
pgrep -af 'face_landmarks|mono2d_body|hobot_codec|mipi_cam' | head -20

echo "=== landmarks ==="
timeout 6 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -10
timeout 5 ros2 topic hz /hobot_mono2d_body_detection 2>&1 | head -8
timeout 5 ros2 topic hz /image 2>&1 | head -8

echo "=== mouth / cup / ui ==="
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
cat /tmp/cup_seek_status.json; echo
curl -s --max-time 2 http://127.0.0.1:8014/api/status > /tmp/_ui.json
python3 -c 'import json;s=json.load(open("/tmp/_ui.json")).get("status",{});print("UI ok",s.get("connected"),s.get("cam_extrinsic"))'

# If landmarks dead, restart face pipeline via existing script
if ! timeout 4 ros2 topic echo /hobot_face_landmarks_detection --once >/tmp/_lm.out 2>&1; then
  echo "LANDMARKS_DEAD — restarting face via start_face_landmarks_gemini.sh"
  if [[ -f /home/sunrise/start_face_landmarks_gemini.sh ]]; then
    # Don't kill usb0 / orbbec more than the script does
    bash /home/sunrise/start_face_landmarks_gemini.sh >/tmp/_face_restart.out 2>&1
    tail -40 /tmp/_face_restart.out
    sleep 8
    timeout 6 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -10
    curl -s --max-time 2 http://127.0.0.1:8011/status; echo
  else
    echo "no face start script"
    cat /tmp/_lm.out | head -20
  fi
else
  echo "LANDMARKS_OK"
  head -15 /tmp/_lm.out
fi
echo DONE
