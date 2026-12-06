#!/bin/bash
set +e
export HOME=/home/sunrise
LOG=/tmp/face_fix_sync1.log
exec >"$LOG" 2>&1
echo "==== $(date -Iseconds) face fix restart BEGIN ===="
sed -i 's/\r$//' /home/sunrise/start_face_landmarks_gemini.sh \
  /home/sunrise/resume_face_bpu.sh \
  /home/sunrise/_restart_face_udp.sh \
  /home/sunrise/gemini_bridge_960.py
chmod +x /home/sunrise/start_face_landmarks_gemini.sh \
  /home/sunrise/resume_face_bpu.sh \
  /home/sunrise/_restart_face_udp.sh
# Ensure scripts live where start expects
cp -f /home/sunrise/gemini_bridge_960.py /home/sunrise/gemini_bridge_960.py
cp -f /home/sunrise/resume_face_bpu.sh /home/sunrise/resume_face_bpu.sh
cp -f /home/sunrise/start_face_landmarks_gemini.sh /home/sunrise/start_face_landmarks_gemini.sh

# Clear handoff/pause so face can run
rm -f /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag

# Confirm Orbbec still up
if ! pgrep -f 'component_container.*camera_container' >/dev/null; then
  echo "WARN: Orbbec camera_container missing — starting gemini pipeline"
  nohup bash /home/sunrise/start_gemini_cup_pipeline.sh >/tmp/cup_stereo_pipeline.log 2>&1 &
  sleep 12
fi

echo "=== starting face stack with FACE_IS_SYNC_MODE=1 ==="
export FACE_IS_SYNC_MODE=1
export FACE_COLOR_COMPRESSED=1
export FACE_BRIDGE_FPS=10
export FACE_CODEC_FPS=30
bash /home/sunrise/start_face_landmarks_gemini.sh
echo "==== start_face done $(date -Iseconds) ===="

echo "=== post procs ==="
pgrep -af 'gemini_bridge|mono2d_body|face_landmarks_detection|hobot_codec|mouth_open|mono2d_watch' | grep -v pgrep || true
echo "=== pause flag ==="
ls -l /tmp/face_bpu_pause.flag 2>/dev/null || echo no_pause
echo "=== bridge ==="
tail -8 /tmp/gemini_bridge_960.log
echo "=== mono2d ==="
tail -15 /tmp/mono2d_body.log
echo "=== face log (no find-ai-fail flood?) ==="
grep -E 'find ai ts|input fps|is_sync|error|Error' /tmp/face_landmarks_gemini.log | tail -25
echo "=== rois ==="
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1
timeout 10 python3 /home/sunrise/_echo_face_rois.py 2>&1 | head -40
echo "=== landmarks echo ==="
timeout 8 ros2 topic echo /hobot_face_landmarks_detection --once 2>&1 | head -80
echo "=== mouth status ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status 2>/dev/null | head -c 600; echo
echo "=== mouth log ==="
tail -20 /tmp/mouth_open_alert.log
echo "==== $(date -Iseconds) face fix restart END ===="