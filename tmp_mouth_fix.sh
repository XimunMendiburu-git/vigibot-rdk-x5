#!/bin/bash
set +e
export HOME=/home/sunrise
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1

pkill -9 -f mouth_open_alert.py 2>/dev/null || true
fuser -k 8011/tcp 2>/dev/null || true
sleep 1
nohup python3 -u /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
echo $! >/tmp/mouth_open_alert.pid
echo mouth=$!
sleep 4

echo "=== HTTP ==="
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:$p/")
  echo ":$p -> $code"
done
echo "=== mouth status ==="
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
sleep 6
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
echo "=== PIDs ==="
printf 'orbbec=%s\n' "$(pgrep -n -f 'ros2 launch orbbec_camera' || echo -)"
printf 'cam=%s\n' "$(pgrep -n -f component_container || echo -)"
printf 'bridge=%s\n' "$(pgrep -n -f gemini_bridge_960.py || echo -)"
printf 'codec=%s\n' "$(pgrep -n -f hobot_codec_republish || echo -)"
printf 'mono2d=%s\n' "$(pgrep -n -f '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' || echo -)"
printf 'landmarks=%s\n' "$(pgrep -n -f '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' || echo -)"
printf 'mouth=%s\n' "$(pgrep -n -f mouth_open_alert.py || echo -)"
printf 'cup=%s\n' "$(pgrep -n -f cup_stereo_distance.py || echo -)"
printf 'ui=%s\n' "$(pgrep -n -f airbot_manual_ui.py || echo -)"
echo "=== cpu ==="
ps -eo pid,pcpu,args --sort=-pcpu | head -9
echo "=== mouth log ==="
tail -8 /tmp/mouth_open_alert.log
echo "=== bridge ==="
tail -3 /tmp/gemini_bridge_960.log
ls /tmp/face_bpu_pause.flag 2>/dev/null || echo 'no pause flag'
