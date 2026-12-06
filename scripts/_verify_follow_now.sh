#!/usr/bin/env bash
set -euo pipefail
sleep 2
echo "=== STATUS ==="
cat /tmp/cup_seek_status.json 2>/dev/null || true
echo
echo "=== LOG ==="
grep -E 'AIRBOT|FOLLOW|approach|enter approach|dry_run|bottle|cup|bowl|wine|servo|armed|FOLLOW_2D|ready dry' /tmp/cup_stereo_distance.log | tail -40
echo "=== FACE/PORTS ==="
curl -sS --max-time 2 -o /dev/null -w 'face=%{http_code}\n' http://127.0.0.1:8000/TogetheROS/ || true
curl -s --max-time 2 http://127.0.0.1:8011/status || true
echo
ss -ltn | grep -E ':8000|:8011|:8012' || true
pgrep -af 'face_landmarks_detection|mono2d_body|cup_stereo|mouth_open|orbbec|gemini_bridge' | grep -v bash | head -15
echo "=== USB ==="
ip -4 addr show usb0 | grep inet || true
echo DONE
