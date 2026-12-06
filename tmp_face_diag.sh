#!/bin/bash
set +e
echo "==== FACE DIAG $(date -Iseconds) ===="
echo "=== procs ==="
pgrep -af 'gemini_bridge|mono2d_body|face_landmarks|hobot_codec|mouth_open|websocket|camera_container|orbbec|mono2d_watch' | grep -v pgrep || echo NONE
echo "=== ports ==="
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
echo "=== bridge log ==="
tail -40 /tmp/gemini_bridge_960.log 2>/dev/null || echo NO_BRIDGE_LOG
echo "=== mono2d log ==="
tail -40 /tmp/mono2d_body.log 2>/dev/null || echo NO_MONO_LOG
echo "=== face landmarks log ==="
tail -50 /tmp/face_landmarks_gemini.log 2>/dev/null || true
ls -lt /tmp/face_landmarks*.log 2>/dev/null | head -5
for f in /tmp/face_landmarks*.log /tmp/face_codec.log; do
  [ -f "$f" ] && echo "--- $f ---" && tail -30 "$f"
done
echo "=== mouth log ==="
tail -30 /tmp/mouth_open_alert.log 2>/dev/null || echo NO_MOUTH_LOG
echo "=== pause flag ==="
ls -l /tmp/face_bpu_pause.flag 2>/dev/null || echo no_pause_flag
echo "=== mouth status ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status 2>/dev/null | head -c 800; echo
echo "=== ROS env + topics ==="
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash 2>/dev/null
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
if [ -f /tmp/fastdds_udp_orbbec.xml ]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  echo "DDS=UDP_ORBBEC"
elif [ -f /opt/tros/humble/lib/hobot_shm/config/shm_fastdds.xml ]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE=/opt/tros/humble/lib/hobot_shm/config/shm_fastdds.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  echo "DDS=SHM"
fi
echo "=== topic list (face/cam) ==="
timeout 8 ros2 topic list 2>&1 | grep -E 'image|hbmem|mono2d|face|camera/color|landmark' || echo NO_TOPICS
echo "=== /image hz ==="
timeout 6 ros2 topic hz /image 2>&1 | head -12
echo "=== color compressed hz ==="
timeout 5 ros2 topic hz /camera/color/image_raw/compressed 2>&1 | head -10
echo "=== color raw hz ==="
timeout 5 ros2 topic hz /camera/color/image_raw 2>&1 | head -10
echo "=== mono2d hz ==="
timeout 6 ros2 topic hz /hobot_mono2d_body_detection 2>&1 | head -10
echo "=== landmarks hz ==="
timeout 6 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -10
echo "=== bridge env ==="
BP=$(pgrep -f 'gemini_bridge_960.py' | head -1)
if [ -n "$BP" ]; then
  tr '\0' '\n' < /proc/$BP/environ | grep -E 'FACE_|CUP_|FASTRTPS|RMW' | sort
fi
echo "==== END DIAG ===="