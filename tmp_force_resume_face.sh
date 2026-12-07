#!/usr/bin/env bash
set -euo pipefail
rm -f /tmp/face_bpu_pause.flag
# Ensure cup is idle so we don't fight YOLO for BPU during mouth-view check.
phase=$(curl -s --max-time 2 http://127.0.0.1:8011/status | python3 -c 'import sys,json; print(json.load(sys.stdin).get("cup_phase"))' 2>/dev/null || echo '?')
echo "cup_phase=$phase"
if [[ "$phase" != "idle" ]]; then
  echo "waiting idle..."
  for i in $(seq 1 90); do
    phase=$(curl -s --max-time 1 http://127.0.0.1:8011/status | python3 -c 'import sys,json; print(json.load(sys.stdin).get("cup_phase"))' 2>/dev/null || echo '?')
    echo "t=$i phase=$phase"
    [[ "$phase" == "idle" ]] && break
    sleep 2
  done
fi

bash /home/sunrise/resume_face_bpu.sh >/tmp/resume_face_now.log 2>&1 || true
sleep 8
echo "=== resume log ==="
tail -40 /tmp/resume_face_now.log || true
echo "=== procs ==="
ps -ef | grep -E 'mono2d_body_detection|face_landmarks_detection|gemini_bridge|websocket_only' | grep -v grep | grep -v hobot_mono2d || true
ps -ef | grep '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' | grep -v grep || echo 'NO_FACE_LM_BIN'
ps -ef | grep '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' | grep -v grep || echo 'NO_MONO_BIN'

echo "=== live mouth ==="
for i in 1 2 3 4 5 6 7 8; do
  curl -s --max-time 1 http://127.0.0.1:8011/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get("cup_phase"), d.get("ratio"), d.get("state"), d.get("open"))'
  sleep 1
done
echo "=== ensure websocket keypoints ==="
if ! pgrep -af 'websocket_only_show_image:=False' >/dev/null; then
  echo "relaunch websocket overlay"
  set +u
  source /opt/ros/humble/setup.bash
  source /opt/tros/humble/setup.bash
  set -u
  export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
  if [[ -f /tmp/fastdds_udp_orbbec.xml ]]; then
    export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
    export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  fi
  for pid in $(pgrep -f '/opt/tros/humble/lib/websocket/websocket' || true); do kill -9 "$pid" 2>/dev/null || true; done
  for pid in $(pgrep -f 'ros2 launch websocket' || true); do kill -9 "$pid" 2>/dev/null || true; done
  fuser -k 8000/tcp 2>/dev/null || true
  sleep 1
  nohup ros2 launch websocket websocket.launch.py \
    websocket_image_topic:=/image \
    websocket_smart_topic:=/hobot_face_landmarks_detection \
    websocket_only_show_image:=False \
    websocket_output_fps:=8 \
    >/tmp/websocket_keypoints.log 2>&1 &
  sleep 3
fi
pgrep -af 'websocket_only_show_image:=False' || true
echo "FORCE_RESUME_DONE"
