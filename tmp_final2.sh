#!/bin/bash
set +e
sleep 8
echo "=== mouth ==="
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
tail -8 /tmp/mouth_open_alert.log
echo "=== HTTP ==="
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:$p/")
  echo ":$p -> $code"
done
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
ps -eo pid,pcpu,args --sort=-pcpu | head -8
grep -E 'is_sync_mode|compressed=' /tmp/gemini_bridge_960.log /tmp/face_landmarks_gemini.log 2>/dev/null | tail -6
