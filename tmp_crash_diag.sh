#!/bin/bash
set +e
echo "=== PORTS ==="
for p in 8000 8011 8012 8014; do
  line=$(ss -ltnp 2>/dev/null | grep -E ":${p}\\b" | head -1)
  if [ -n "$line" ]; then
    echo ":$p LISTEN  $line"
  else
    echo ":$p FREE"
  fi
done
echo "=== HTTP ==="
for p in 8000 8011 8012 8014; do
  c=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 3 "http://127.0.0.1:${p}/" 2>/dev/null || echo fail)
  echo ":$p -> $c"
done
echo "=== STATUS 8011 ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status 2>/dev/null; echo
echo "=== STATUS 8012 ==="
curl -sS --max-time 2 http://127.0.0.1:8012/status 2>/dev/null; echo
echo "=== FLAGS ==="
for f in /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/mouth_handoff.flag /tmp/airbot_estop.flag; do
  if [ -e "$f" ]; then ls -la "$f"; else echo "absent $f"; fi
done
echo "=== PIDFILES ==="
for f in /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid /tmp/face_landmarks_launch.pid /tmp/face_gemini_pipeline.pid /tmp/gemini_bridge_960.pid /tmp/cup_stereo_pipeline.pgid /tmp/airbot_manual_ui.pid; do
  if [ -f "$f" ]; then
    p=$(cat "$f" 2>/dev/null)
    alive=no
    kill -0 "$p" 2>/dev/null && alive=yes
    echo "$f -> $p alive=$alive"
  else
    echo "absent $f"
  fi
done
echo "=== PROCS ==="
pgrep -af 'mouth_open_alert|cup_stereo_distance|gemini_bridge|face_landmarks|orbbec_camera|camera_container|airbot_manual|websocket|start_face_landmarks_gemini|start_gemini_cup|mono2d_body|hobot_codec' 2>/dev/null | grep -v 'pgrep -af' | head -80
echo "=== ORBBEC ==="
pgrep -af 'orbbec_camera|gemini_330|camera_container' 2>/dev/null | grep -v 'pgrep -af' | head -20 || echo none
