#!/bin/bash
set +e
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
  echo "=== $(date -Iseconds) poll $i ==="
  curl -s --max-time 2 http://127.0.0.1:8011/status 2>/dev/null | head -c 450; echo
  phase=$(curl -s --max-time 2 http://127.0.0.1:8011/status 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin).get('cup_phase','?'))" 2>/dev/null)
  echo "phase=$phase"
  pgrep -af 'cup_stereo_distance|airbot_manual_ui' | grep -v pgrep || echo 'no cup/ui'
  tail -3 /tmp/cup_stereo_distance.log
  if [ "$phase" = "idle" ] || [ "$phase" = "error" ]; then
    echo "settled phase=$phase"
    break
  fi
  if ! pgrep -f cup_stereo_distance.py >/dev/null; then
    echo "CUP DIED"
    tail -40 /tmp/cup_stereo_distance.log
    break
  fi
  sleep 5
done
echo "=== final ports ==="
for p in 8000 8011 8012 8014; do
  echo -n ":$p "; curl -s -o /dev/null -w '%{http_code}\n' --max-time 3 http://127.0.0.1:$p/ || echo fail
done
# If UI still down after idle, restart it
if ! curl -s -o /dev/null --max-time 2 http://127.0.0.1:8014/; then
  echo "UI down — restart"
  export HOME=/home/sunrise AIRBOT_FORCE_LIVE=1 AIRBOT_DRY_RUN=0
  bash /home/sunrise/start_airbot_manual_ui.sh
  sleep 2
fi
# If face paused and idle, resume
if [ -f /tmp/face_bpu_pause.flag ]; then
  echo "resume face after grasp"
  bash /home/sunrise/resume_face_bpu.sh
fi
echo "=== PIDs final ==="
pgrep -af 'gemini_bridge_960|mouth_open_alert|cup_stereo_distance|airbot_manual_ui|mono2d_body_detection/mono2d|face_landmarks_detection/face|hobot_codec_republish|camera_container|orbbec_camera' | grep -v pgrep | head -20
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
ps -eo pid,pcpu,args --sort=-pcpu | head -8
