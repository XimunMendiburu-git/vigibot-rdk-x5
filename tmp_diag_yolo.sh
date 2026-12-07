#!/usr/bin/env bash
set +e
echo "===== PORTS ====="
ss -lntp 2>/dev/null | grep -E ':8000|:8011|:8012|:8014' || netstat -lntp 2>/dev/null | grep -E ':8000|:8011|:8012|:8014' || true
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:$p/" 2>/dev/null || echo fail)
  echo "HTTP :$p -> $code"
done

echo "===== PROCS ====="
echo "-- orbbec / gemini --"
pgrep -af 'orbbec|component_container|gemini_cup|gemini_bridge|start_gemini' | grep -v pgrep || echo NONE
echo "-- bridge / websocket --"
pgrep -af 'websocket_only_show_image|gemini_bridge_960|bridge' | grep -v pgrep | head -10 || echo NONE
echo "-- cup_stereo_distance --"
pgrep -af 'cup_stereo_distance' | grep -v pgrep || echo NONE
if [[ -f /tmp/cup_stereo_distance.pid ]]; then
  echo "pidfile=$(cat /tmp/cup_stereo_distance.pid)"
  kill -0 "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null && echo pidfile_alive=YES || echo pidfile_alive=NO
fi
echo "-- YOLO related --"
pgrep -af 'yolo|hobot_dnn|dnn_node' | grep -v pgrep | head -15 || echo NONE
echo "-- mouth --"
pgrep -af 'mouth_open_alert' | grep -v pgrep || echo NONE
echo "-- UI / face / mono --"
pgrep -af 'airbot_manual_ui|mono2d_body|face_landmarks|resume_face' | grep -v pgrep | head -15 || echo NONE

echo "===== FLAGS ====="
ls -l /tmp/face_bpu_pause.flag /tmp/cup_seek_active.flag /tmp/airbot_estop.flag 2>&1 || true

echo "===== CUP LOG TAIL (120) ====="
if [[ -f /tmp/cup_stereo_distance.log ]]; then
  wc -l /tmp/cup_stereo_distance.log
  tail -n 120 /tmp/cup_stereo_distance.log
else
  echo NO_LOG
fi

echo "===== CUP LOG ERRORS ====="
grep -Ein 'Traceback|Error|Exception|OOM|Killed|BPU|bpu|segfault|SIG|dead|failed|FATAL|Cannot|errno' /tmp/cup_stereo_distance.log 2>/dev/null | tail -40 || true

echo "===== DMESG OOM / BPU ====="
dmesg -T 2>/dev/null | grep -Ei 'oom|killed process|Out of memory|bpu|hbmem|ion' | tail -30 || true
dmesg 2>/dev/null | grep -Ei 'oom|killed process|Out of memory|bpu|hbmem|ion' | tail -30 || true

echo "===== LOAD / MEM ====="
uptime
free -h
cat /proc/loadavg
ps -eo pid,rss,pcpu,comm --sort=-rss | head -20

echo "===== DIAG_DONE ====="
