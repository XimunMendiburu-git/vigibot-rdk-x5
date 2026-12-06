#!/bin/bash
set +e
echo "=== kill duplicate cup (keep oldest with :8012) ==="
mapfile -t cups < <(pgrep -f '/home/sunrise/cup_stereo_distance.py' || true)
echo "cups: ${cups[*]}"
# Keep the one listening on 8012
keep=$(ss -tlnp 2>/dev/null | awk '/:8012/ {print; exit}')
echo "ss: $keep"
keep_pid=$(echo "$keep" | grep -oP 'pid=\K[0-9]+' | head -1)
echo "keep_pid=$keep_pid"
for p in "${cups[@]}"; do
  if [ -n "$keep_pid" ] && [ "$p" = "$keep_pid" ]; then
    echo "keep $p"
    continue
  fi
  # also keep if only one
  if [ "${#cups[@]}" -eq 1 ]; then
    echo "only one $p"
    continue
  fi
  if [ -n "$keep_pid" ] && [ "$p" != "$keep_pid" ]; then
    echo "kill dup $p"
    kill -9 "$p" 2>/dev/null || true
  fi
done
# If no keep_pid, kill all but first
if [ -z "$keep_pid" ] && [ "${#cups[@]}" -gt 1 ]; then
  for p in "${cups[@]:1}"; do
    echo "kill extra $p"
    kill -9 "$p" 2>/dev/null || true
  done
fi
sleep 2
echo "=== remaining cups ==="
pgrep -af cup_stereo_distance | grep -v pgrep
echo "=== wait landmarks settle 12s ==="
sleep 12
echo "=== health ==="
for p in 8000 8011 8012 8014; do
  echo -n ":$p "; curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 http://127.0.0.1:$p/
done
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
tail -6 /tmp/mouth_open_alert.log
tail -5 /tmp/gemini_bridge_960.log
echo "=== PIDs ==="
printf 'orbbec='; pgrep -n -f 'ros2 launch orbbec_camera'; echo
printf 'cam='; pgrep -n -f 'component_container'; echo
printf 'bridge='; pgrep -n -f 'gemini_bridge_960.py'; echo
printf 'codec='; pgrep -n -f hobot_codec_republish; echo
printf 'mono2d='; pgrep -n -f '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection'; echo
printf 'landmarks='; pgrep -n -f '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection'; echo
printf 'mouth='; pgrep -n -f mouth_open_alert.py; echo
printf 'cup='; pgrep -n -f cup_stereo_distance.py; echo
printf 'ui='; pgrep -n -f airbot_manual_ui.py; echo
ps -eo pid,pcpu,args --sort=-pcpu | head -8
grep -E 'is_sync_mode' /tmp/face_landmarks_gemini.log | tail -2
ls /tmp/face_bpu_pause.flag 2>/dev/null || echo 'no pause flag'
