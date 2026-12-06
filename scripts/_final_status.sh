#!/usr/bin/env bash
set -euo pipefail
echo "=== PORTS ==="
ss -ltn | grep -E ':8000|:8011|:8012|:8015' || true
echo "=== PROCS ==="
pgrep -af 'face_landmarks_detection|mono2d_body|cup_stereo|mouth_open|orbbec|gemini_bridge|websocket|nginx|ee_teleop' | grep -v bash | head -20 || true
echo "=== CUP ==="
cat /tmp/cup_seek_status.json 2>/dev/null || true
echo
echo "=== MOUTH ==="
curl -s --max-time 2 http://127.0.0.1:8011/status || true
echo
echo "=== FACE HTTP ==="
curl -sS --max-time 2 -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8000/TogetheROS/ || true
echo "=== USB ==="
ip -4 addr show usb0 | grep inet || true
echo "=== LOG TAIL ==="
grep -E 'AIRBOT ready|FOLLOW|approach|infer_busy|bottle|cup|dry_run|enter approach' /tmp/cup_stereo_distance.log | tail -20 || true
echo DONE
