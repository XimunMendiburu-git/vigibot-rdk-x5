#!/bin/bash
set +e
source /opt/ros/humble/setup.bash >/dev/null 2>&1
source /opt/tros/humble/setup.bash >/dev/null 2>&1
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

echo "=== bridge banner ==="
grep -E 'gemini_bridge_960 →|sub raw|sub compressed' /tmp/gemini_bridge_960.log | tail -5
echo "=== mouth x3 ==="
for i in 1 2 3; do
  curl -s --max-time 2 http://127.0.0.1:8011/status
  echo
  sleep 2
done
echo "=== mono2d fps ==="
tail -8 /tmp/mono2d_body.log
echo "=== landmarks recent (fail vs ok) ==="
tail -40 /tmp/face_landmarks_gemini.log | grep -E 'find ai ts|input fps|is_sync' | tail -20
echo "=== face rois ==="
timeout 10 python3 /home/sunrise/_echo_face_rois.py 2>&1 | head -50
echo "=== landmarks echo ==="
timeout 8 ros2 topic echo /hobot_face_landmarks_detection --once 2>&1 | head -80
echo "=== cup status ==="
curl -s --max-time 2 http://127.0.0.1:8012/  -o /dev/null -w 'cup_root:%{http_code}\n'
curl -s --max-time 2 http://127.0.0.1:8012/status 2>/dev/null | head -c 400; echo
echo "=== load/bpu ==="
uptime
cat /sys/devices/system/bpu/bpu0/ratio 2>/dev/null
free -h | head -2
echo "=== top cpu ==="
ps -eo pid,pcpu,rss,args --sort=-pcpu | head -12
echo "=== ports ==="
ss -tlnp | grep -E ':8000|:8011|:8012|:8014'
