#!/usr/bin/env bash
# One-shot health check for face + cup follow (no loops).
set -euo pipefail

echo "=== PROCS ==="
pgrep -af 'cup_stereo_distance|mouth_open_alert|gemini_bridge|orbbec_camera|face_landmarks_detection|mono2d_body|websocket|nginx' \
  | grep -v 'bash\|pgrep' | head -20 || true

echo "=== PORTS ==="
ss -ltn | grep -E ':8000|:8011|:8012|:8015' || true

echo "=== FACE UI ==="
curl -sS --max-time 2 -o /dev/null -w 'face_http=%{http_code}\n' http://127.0.0.1:8000/TogetheROS/ || echo 'face_http=fail'
if [[ -f /tmp/face_bpu_pause.flag ]]; then
  echo "face_bpu=PAUSED (YOLO seek owns BPU; bridge/video may stay up)"
  cat /tmp/face_bpu_pause.flag
else
  echo "face_bpu=ACTIVE"
fi
pgrep -af 'face_landmarks_detection|mono2d_body_detection' | grep -v bash | head -5 || echo "no face BPU procs"

echo "=== MOUTH :8011 ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status || echo 'mouth_down'
echo

echo "=== CUP STATUS ==="
if [[ -f /tmp/cup_seek_status.json ]]; then
  python3 - <<'PY'
import json
d=json.load(open("/tmp/cup_seek_status.json"))
keys=["phase","cup_found","cup_name","cup_score","bbox","message","distance_cm","x_m","y_m","z_m","iso","flux_kill_reason"]
print({k:d.get(k) for k in keys})
PY
else
  echo "no /tmp/cup_seek_status.json"
fi

echo "=== CUP PID ==="
pgrep -af '/home/sunrise/cup_stereo_distance.py' | grep -v bash || echo 'cup_DEAD'

echo "=== AIRBOT / FOLLOW LOGS ==="
grep -E 'AIRBOT ready|dry_run|FOLLOW_2D|FOLLOW 2D|enter approach|approach Δ|infer_busy watchdog|connect failed|armed|bottle|cup |bowl|wine' \
  /tmp/cup_stereo_distance.log 2>/dev/null | tail -40 || echo 'no log'

echo "=== USB ==="
ip -4 addr show usb0 | grep inet || echo 'usb0_missing'

echo "DONE"
