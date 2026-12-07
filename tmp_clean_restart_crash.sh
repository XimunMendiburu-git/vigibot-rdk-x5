#!/bin/bash
set +e
export HOME=/home/sunrise
cd /home/sunrise

echo "==== $(date -Iseconds) clean restart after crash ===="

echo "=== [1] yield UI lease (best-effort) ==="
curl -s -m 1 -X POST http://127.0.0.1:8014/api/yield \
  -H 'Content-Type: application/json' -d '{}' || echo "yield skipped (UI down)"
echo

echo "=== [2] clear stuck flags ==="
rm -f /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag \
  /tmp/cup_seek_active.flag /tmp/mouth_handoff.flag \
  /tmp/cup_seek_status.json 2>/dev/null || true
ls /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag 2>&1 || echo "flags cleared"

echo "=== [3] stop mouth + cup only (keep Orbbec) ==="
for f in /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid; do
  if [ -f "$f" ]; then
    p=$(cat "$f" 2>/dev/null)
    echo "kill pidfile $f -> $p"
    kill "$p" 2>/dev/null || true
    sleep 0.3
    kill -9 "$p" 2>/dev/null || true
    rm -f "$f"
  fi
done
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
fuser -k 8011/tcp 8012/tcp 2>/dev/null || true
sleep 1
echo "orbbec still:"
pgrep -af 'orbbec_camera|camera_container' | grep -v pgrep | head -5 || echo "ORBBEC MISSING"

echo "=== [4] face: resume or start gemini ==="
FACE_ALIVE=0
if pgrep -f 'face_landmarks_detection' >/dev/null 2>&1 && \
   pgrep -f 'gemini_bridge_960.py' >/dev/null 2>&1; then
  FACE_ALIVE=1
  echo "face stack alive — resume BPU"
  if [ -x /home/sunrise/resume_face_bpu.sh ]; then
    bash /home/sunrise/resume_face_bpu.sh >/tmp/resume_face_crash.log 2>&1 || true
  fi
else
  echo "face stack incomplete — start_face_landmarks_gemini.sh"
  nohup bash /home/sunrise/start_face_landmarks_gemini.sh >/tmp/face_start_crash.log 2>&1 &
  sleep 8
fi
# Ensure pause flag stays clear after resume/start
rm -f /tmp/face_bpu_pause.flag 2>/dev/null || true

echo "=== [5] start mouth ==="
bash /home/sunrise/start_mouth_open_alert.sh
sleep 1

echo "=== [6] start cup_seek PUSH=0.35 offer=0.10 ==="
unset AIRBOT_GRASP_PUSH_M AIRBOT_GRASP_RETREAT_M AIRBOT_FACE_OFFER_DIST_M 2>/dev/null || true
export AIRBOT_GRASP_PUSH_M=0.35
export AIRBOT_GRASP_RETREAT_M=0.35
export AIRBOT_FACE_OFFER_DIST_M=0.10
bash /home/sunrise/start_cup_seek.sh
sleep 2

echo "=== [7] start UI :8014 ==="
if [ -x /home/sunrise/start_airbot_manual_ui.sh ]; then
  bash /home/sunrise/start_airbot_manual_ui.sh
else
  echo "WARN: missing start_airbot_manual_ui.sh"
fi
sleep 2

echo "=== [8] verify ==="
echo "PORTS:"
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
echo "HTTP:"
for p in 8000 8011 8012 8014; do
  c=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 3 "http://127.0.0.1:${p}/" 2>/dev/null || echo fail)
  echo "  :$p -> $c"
done
echo "MOUTH /status:"
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
echo "CUP /status (if any):"
curl -sS --max-time 2 http://127.0.0.1:8012/status 2>/dev/null | head -c 400; echo
echo "FLAGS:"
for f in /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag; do
  if [ -e "$f" ]; then ls -la "$f"; else echo "absent $f"; fi
done
echo "PIDS:"
for f in /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid /tmp/airbot_manual_ui.pid /tmp/gemini_bridge_960.pid /tmp/cup_stereo_pipeline.pgid; do
  if [ -f "$f" ]; then
    p=$(cat "$f")
    alive=no; kill -0 "$p" 2>/dev/null && alive=yes
    echo "  $f=$p alive=$alive"
  else
    echo "  absent $f"
  fi
done
echo "PROCS:"
pgrep -af 'mouth_open_alert.py|cup_stereo_distance.py|airbot_manual_ui.py|gemini_bridge_960|orbbec_camera|camera_container|face_landmarks_detection|nginx' \
  | grep -v 'pgrep -af' | head -40
echo "==== $(date -Iseconds) clean restart done ===="
