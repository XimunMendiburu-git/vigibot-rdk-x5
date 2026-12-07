#!/usr/bin/env bash
set -euo pipefail
set +e

echo "===== PRE STATUS ====="
echo "ports:"
ss -lntp 2>/dev/null | grep -E ':8000|:8011|:8012|:8014' || true
echo "cup pid: $(cat /tmp/cup_stereo_distance.pid 2>/dev/null || echo none)"
pgrep -af 'cup_stereo_distance' | grep -v pgrep || echo 'no cup'
echo "face_bpu_pause:"; ls -l /tmp/face_bpu_pause.flag 2>&1 || echo none
echo "mouth:"; curl -s --max-time 2 http://127.0.0.1:8011/status || true
echo
echo "grep YOLO/phase:"; grep -E 'YOLO|PHASE|idle|center_timeout|BPU|loaded|ready|armed' /tmp/cup_stereo_distance.log | tail -40 || true

# Keep camera / orbbec / bridge / nginx / mouth / UI alive.
# Only restart cup seek + free BPU contention.

echo "===== FREE BPU / STOP CUP ====="
# Stop cup node only
if [[ -f /tmp/cup_stereo_distance.pid ]]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
  sleep 1
  kill -9 "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 0.5
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag
# Do NOT touch ESTOP

# Clear sticky face pause + resume face stack if needed so BPU is clean before cup reload
if [[ -f /tmp/face_bpu_pause.flag ]]; then
  rm -f /tmp/face_bpu_pause.flag
  echo "cleared face_bpu_pause.flag"
fi
if [[ -x /home/sunrise/resume_face_bpu.sh ]]; then
  bash /home/sunrise/resume_face_bpu.sh >/tmp/resume_face_before_cup_restart.log 2>&1 || true
  echo "ran resume_face_bpu.sh"
fi
# Brief settle so face+cup don't fight on load
sleep 1

echo "===== VERIFY CAMERA STILL UP ====="
ss -lntp 2>/dev/null | grep -E ':8000|:8011|:8014' || true
pgrep -af 'orbbec_camera|component_container|gemini_bridge_960|websocket.launch' | grep -v pgrep | head -10 || true

echo "===== START CUP SEEK ====="
: >/tmp/cup_stereo_distance.log
bash /home/sunrise/start_cup_seek.sh
echo "start_exit=$?"

NEWPID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || echo '')
echo "new_pid=$NEWPID"

# Wait for YOLO loaded / ready
ok=0
for i in $(seq 1 40); do
  if grep -E 'YOLO loaded|YOLO kept warm|preload|ready|mjpeg.*8012|listening|CUP_MJPEG' /tmp/cup_stereo_distance.log >/dev/null 2>&1; then
    if grep -q 'YOLO loaded' /tmp/cup_stereo_distance.log; then
      echo "YOLO_LOADED after ${i}s"
      ok=1
      break
    fi
  fi
  # also accept process + port
  if ss -lntp 2>/dev/null | grep -q ':8012'; then
    if grep -q 'YOLO loaded' /tmp/cup_stereo_distance.log 2>/dev/null; then
      echo "YOLO_LOADED+8012 after ${i}s"
      ok=1
      break
    fi
  fi
  sleep 1
done

echo "===== POST VERIFY ====="
ss -lntp 2>/dev/null | grep -E ':8000|:8011|:8012|:8014' || true
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:$p/" 2>/dev/null || echo fail)
  echo "HTTP :$p -> $code"
done
echo "procs:"
pgrep -af 'cup_stereo_distance|mouth_open_alert|airbot_manual_ui|gemini_bridge|orbbec_camera|component_container|face_landmarks|mono2d_body' | grep -v pgrep || true
echo "pidfile=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)"
kill -0 "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null && echo cup_alive=YES || echo cup_alive=NO
echo "--- env push/gates ---"
PID=$(cat /tmp/cup_stereo_distance.pid)
tr '\0' '\n' </proc/$PID/environ | grep -E 'AIRBOT_GRASP_PUSH_M|AIRBOT_GRASP_HEIGHT_TOL|AIRBOT_GRASP_V_TOL|AIRBOT_GRASP_Z_TOL|AIRBOT_CENTER_GOOD' | sort || true
echo "--- log head/tail ---"
head -n 40 /tmp/cup_stereo_distance.log
echo '...'
tail -n 40 /tmp/cup_stereo_distance.log
echo "ok_flag=$ok"
echo "===== FIX_DONE ====="
