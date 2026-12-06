#!/bin/bash
set +e
echo "==== DIG2 $(date -Iseconds) ===="

echo "=== mouth live status x3 ==="
for i in 1 2 3; do
  curl -s --max-time 2 http://127.0.0.1:8011/status
  echo
  sleep 1
done

echo "=== landmarks fail storm (window) ==="
echo "find_ai_ts last80=$(tail -80 /tmp/face_landmarks_gemini.log 2>/dev/null | grep -c 'find ai ts')"
echo "RESOURCE last80=$(tail -80 /tmp/face_landmarks_gemini.log 2>/dev/null | grep -c RESOURCE_EXHAUSTED)"
grep -E 'find ai ts|RESOURCE|error|Error|fail|is_sync' /tmp/face_landmarks_gemini.log 2>/dev/null | tail -20
echo "--- landmarks raw tail ---"
tail -40 /tmp/face_landmarks_gemini.log 2>/dev/null

echo "=== mono2d errors ==="
grep -EIE 'error|Error|RESOURCE|fail|sync' /tmp/mono2d_body.log 2>/dev/null | tail -15
tail -15 /tmp/mono2d_body.log 2>/dev/null

echo "=== bridge drops / fps ==="
grep -E 'STAGE bridge|error|Error|drop' /tmp/gemini_bridge_960.log 2>/dev/null | tail -15

echo "=== mouth bad landmark / no face ==="
grep -EIE 'bad landmark|no face|idle|handoff|accumul|STAGE|alert|OPEN|closed|ratio|ROS|ImportError|traceback|Error' /tmp/mouth_open_alert.log 2>/dev/null | tail -40
echo "--- mouth head (startup) ---"
head -40 /tmp/mouth_open_alert.log 2>/dev/null

echo "=== cup waiting / lease ==="
grep -EIE 'lease|yield|armed|waiting|mouth|IDLE|idle|approach|grasp|pause|flag|preempt|deny|grab' /tmp/cup_stereo_distance.log 2>/dev/null | tail -40

echo "=== UI last_ok / lease holders ==="
curl -s --max-time 2 http://127.0.0.1:8014/api/status; echo
ls -la /tmp/*lease* /tmp/*arm* /tmp/face_bpu* /tmp/mouth*flag* /tmp/cup*flag* 2>/dev/null
echo "pause_exists=$([ -f /tmp/face_bpu_pause.flag ] && echo YES || echo NO)"

echo "=== face topic hz quick ==="
set +u
source /opt/ros/humble/setup.bash >/dev/null 2>&1
source /opt/tros/humble/setup.bash >/dev/null 2>&1
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
if [ -f /tmp/fastdds_udp_orbbec.xml ]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
fi
timeout 5 ros2 topic hz /hobot_face_landmarks_detection 2>&1 | head -12
timeout 5 ros2 topic hz /hobot_mono2d_body_detection 2>&1 | head -10
timeout 5 ros2 topic hz /image 2>&1 | head -10

echo "=== mouth process fds / threads ==="
MP=$(pgrep -n -f mouth_open_alert.py)
echo "mouth_pid=$MP"
if [ -n "$MP" ]; then
  ls /proc/$MP/fd 2>/dev/null | wc -l
  tr '\0' '\n' < /proc/$MP/environ 2>/dev/null | grep -E 'ROS|RMW|FASTRTPS|MOUTH|HOLD' | sort
fi

echo "=== CPU snapshot again ==="
ps -eo pid,pcpu,rss,args --sort=-pcpu | head -10
uptime
echo "bpu0=$(cat /sys/devices/system/bpu/bpu0/ratio 2>/dev/null)"

echo "=== duplicate procs? ==="
echo "bridge_n=$(pgrep -c -f gemini_bridge_960.py)"
echo "mouth_n=$(pgrep -c -f mouth_open_alert.py)"
echo "cup_n=$(pgrep -c -f cup_stereo_distance.py)"
echo "ui_n=$(pgrep -c -f airbot_manual_ui.py)"
echo "mono_n=$(pgrep -c -f mono2d_body_detection/mono2d_body_detection)"
echo "face_n=$(pgrep -c -f face_landmarks_detection/face_landmarks_detection)"

echo "==== END DIG2 ===="
