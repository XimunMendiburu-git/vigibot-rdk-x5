#!/bin/bash
set +e
echo "=== HTTP ==="
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:$p/)
  echo ":$p -> $code"
done
echo "=== mouth ==="
curl -s --max-time 3 http://127.0.0.1:8011/status; echo
echo "=== bridge banner+fps ==="
grep -E 'gemini_bridge_960 →|STAGE bridge' /tmp/gemini_bridge_960.log | tail -6
echo "=== face sync args ==="
pgrep -af 'mono2d_body_detection/mono2d|face_landmarks_detection/face' | grep -v pgrep | head -6
echo "=== pause flag ==="
ls -la /tmp/face_bpu_pause.flag 2>/dev/null || echo 'no pause'
echo "=== PIDs ==="
printf 'orbbec_launch='; pgrep -n -f 'ros2 launch orbbec_camera' || echo -
printf 'camera_container='; pgrep -n -f 'component_container.*camera' || echo -
printf 'bridge='; pgrep -n -f 'gemini_bridge_960.py' || echo -
printf 'codec='; pgrep -n -f 'hobot_codec_republish' || echo -
printf 'mono2d='; pgrep -n -f '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' || echo -
printf 'landmarks='; pgrep -n -f '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' || echo -
printf 'mouth='; pgrep -n -f '/home/sunrise/mouth_open_alert.py' || echo -
printf 'cup='; pgrep -n -f '/home/sunrise/cup_stereo_distance.py' || echo -
printf 'ui='; pgrep -n -f 'airbot_manual_ui.py' || echo -
echo
echo "=== top ==="
ps -eo pid,pcpu,rss,args --sort=-pcpu | head -12
echo "=== mouth STAGE ==="
tail -8 /tmp/mouth_open_alert.log
echo "=== landmarks fails last 15s window ==="
tail -30 /tmp/face_landmarks_gemini.log | grep -c 'find ai ts' || true
tail -5 /tmp/face_landmarks_gemini.log
echo "=== soft_reface done? ==="
tail -3 /tmp/soft_reface.log
echo "=== load ==="
uptime
