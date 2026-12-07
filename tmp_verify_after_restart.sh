#!/bin/bash
set +e
sleep 2
echo HTTP
for p in 8000 8011 8012 8014; do
  c=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 3 "http://127.0.0.1:${p}/" 2>/dev/null || echo fail)
  echo ":$p=$c"
done
echo MOUTH
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
echo PIDS
for f in mouth_open_alert cup_stereo_distance airbot_manual_ui gemini_bridge_960; do
  pf=/tmp/${f}.pid
  if [ -f "$pf" ]; then
    p=$(cat "$pf")
    a=dead
    kill -0 "$p" 2>/dev/null && a=alive
    echo "$f=$p $a"
  else
    echo "$f=absent"
  fi
done
echo ORBBEC
pgrep -af 'orbbec_camera|camera_container' | grep -v pgrep | head -3
echo FLAGS
for f in /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag; do
  if [ -e "$f" ]; then echo "present $f"; else echo "absent $f"; fi
done
