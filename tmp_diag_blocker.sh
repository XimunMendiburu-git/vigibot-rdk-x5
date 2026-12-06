#!/bin/bash
set +e
echo "==== DIAG BLOCKER $(date -Iseconds) ===="

echo "=== 1) HTTP ports ==="
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:$p/" 2>/dev/null || echo 000)
  echo ":$p -> $code"
done
echo "--- :8011/status ---"
curl -s --max-time 3 http://127.0.0.1:8011/status 2>/dev/null; echo
echo "--- :8012/status ---"
curl -s --max-time 3 http://127.0.0.1:8012/status 2>/dev/null; echo
echo "--- :8014/api/status ---"
curl -s --max-time 3 http://127.0.0.1:8014/api/status 2>/dev/null; echo
echo "--- :8000 head ---"
curl -s -o /dev/null -w 'face8000=%{http_code}\n' --max-time 3 http://127.0.0.1:8000/TogetheROS/ 2>/dev/null || echo face8000=000

echo "=== 2) Processes (pid cpu rss) ==="
for pat in \
  'ros2 launch orbbec_camera' \
  'component_container.*camera|camera_container' \
  'gemini_bridge_960.py' \
  'hobot_codec_republish' \
  '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' \
  '/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection' \
  '/home/sunrise/mouth_open_alert.py|mouth_open_alert.py' \
  '/home/sunrise/cup_stereo_distance.py|cup_stereo_distance.py' \
  'airbot_manual_ui.py'
do
  echo "-- $pat --"
  pgrep -af "$pat" 2>/dev/null | grep -v pgrep | head -5 || echo DEAD
done
echo "--- top CPU ---"
ps -eo pid,stat,pcpu,pmem,rss,args --sort=-pcpu | head -18
echo "--- D-state / zombies ---"
ps -eo pid,stat,pcpu,args | awk '$2 ~ /D|Z/ {print}' | head -20
echo "NONE_IF_EMPTY above"

echo "=== 3) Flags / locks ==="
ls -la /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/airbot_estop.flag /tmp/*lock* /tmp/*lease* 2>/dev/null
echo "--- flag contents ---"
for f in /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/airbot_estop.flag; do
  if [ -f "$f" ]; then echo "FILE $f:"; cat "$f"; echo; fi
done
echo "--- cup_seek_status.json ---"
cat /tmp/cup_seek_status.json 2>/dev/null; echo
ls -la /tmp/cup_seek_status.json 2>/dev/null

echo "=== 4) Load / mem / BPU ==="
uptime
free -h | head -3
if [ -r /sys/devices/system/bpu/bpu0/ratio ]; then
  echo "bpu0=$(cat /sys/devices/system/bpu/bpu0/ratio) bpu1=$(cat /sys/devices/system/bpu/bpu1/ratio 2>/dev/null)"
elif command -v hrut_smi >/dev/null 2>&1; then
  hrut_smi 2>/dev/null | head -20
else
  ls /sys/class/misc/bpu* 2>/dev/null | head -5
  cat /sys/devices/system/bpu/*/ratio 2>/dev/null
fi
nproc
cat /proc/loadavg

echo "=== 5) Log tails / greps ==="
echo "--- gemini_bridge ---"
tail -25 /tmp/gemini_bridge_960.log 2>/dev/null || echo NO_BRIDGE
echo "--- mono2d ---"
tail -20 /tmp/mono2d_body.log 2>/dev/null || echo NO_MONO
echo "--- face_landmarks (tail) ---"
tail -25 /tmp/face_landmarks_gemini.log 2>/dev/null || echo NO_LANDMARKS
echo "--- face_landmarks fail counts (last 80 lines) ---"
tail -80 /tmp/face_landmarks_gemini.log 2>/dev/null | grep -c 'find ai ts' || true
tail -80 /tmp/face_landmarks_gemini.log 2>/dev/null | grep -cE 'RESOURCE_EXHAUSTED|bad landmark|fail' || true
echo "--- mouth_open_alert ---"
tail -30 /tmp/mouth_open_alert.log 2>/dev/null || echo NO_MOUTH
echo "--- cup_stereo_distance (errors/phase) ---"
grep -E 'phase|IDLE|approach|grasp|lease|RESOURCE|ERROR|error|stuck|waiting|dry_run|pause|yield|armed|fail|Stage|STAGE' /tmp/cup_stereo_distance.log 2>/dev/null | tail -40
echo "--- cup last 30 ---"
tail -30 /tmp/cup_stereo_distance.log 2>/dev/null || echo NO_CUP
echo "--- mouth STAGE lines ---"
grep -E 'STAGE|idle|bad landmark|handoff|accumul|no face|waiting|ROS|lease' /tmp/mouth_open_alert.log 2>/dev/null | tail -25

echo "=== 6) Face sync args ==="
pgrep -af 'mono2d_body_detection/mono2d|face_landmarks_detection/face' | grep -v pgrep | head -8
BP=$(pgrep -n -f 'gemini_bridge_960.py')
if [ -n "$BP" ]; then
  echo "bridge_env:"
  tr '\0' '\n' < /proc/$BP/environ 2>/dev/null | grep -E 'FACE_|FPS|SYNC|COMPRESS|RAW' | sort
fi
CP=$(pgrep -n -f 'cup_stereo_distance.py')
if [ -n "$CP" ]; then
  echo "cup_env:"
  tr '\0' '\n' < /proc/$CP/environ 2>/dev/null | grep -E 'AIRBOT_|CUP_|DRY|FOLLOW|PUSH|PAUSE' | sort
fi
UP=$(pgrep -n -f 'airbot_manual_ui.py')
if [ -n "$UP" ]; then
  echo "ui_env:"
  tr '\0' '\n' < /proc/$UP/environ 2>/dev/null | grep -E 'AIRBOT_|LEASE|DRY' | sort
fi

echo "=== 7) ss listeners ==="
ss -ltnp 2>/dev/null | grep -E ':8000|:8011|:8012|:8014' || true

echo "=== 8) lsof locks interesting ==="
ls -la /tmp/*.pid 2>/dev/null | head -20
for pf in /tmp/gemini_bridge_960.pid /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid /tmp/airbot_manual_ui.pid; do
  if [ -f "$pf" ]; then
    pid=$(cat "$pf")
    alive=n
    kill -0 "$pid" 2>/dev/null && alive=y
    echo "$pf -> $pid alive=$alive"
  fi
done

echo "==== END DIAG ===="
