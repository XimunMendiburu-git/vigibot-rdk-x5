#!/usr/bin/env bash
# Quick status for mouth-tube autonomous mode.
set -euo pipefail
echo "=== ports ==="
ss -ltn | grep -E ':8000|:8011|:8013|:8015' || true
echo "=== procs ==="
pgrep -af 'mouth_approach_ptp|face_landmarks|mono2d_body|orbbec|gemini_bridge|cup_stereo' \
  | grep -v bash | head -25 || true
echo "=== approach JSON ==="
cat /tmp/mouth_approach_status.json 2>/dev/null || echo "(no status yet)"
echo
echo "=== HTTP :8013 ==="
curl -sS --max-time 2 http://127.0.0.1:8013/status || echo "8013 down"
echo
echo "=== log (phase/PTP) ==="
grep -E 'phase|PTP|AIRBOT|ready|ESTOP|bouche' /tmp/mouth_approach_ptp.log 2>/dev/null | tail -30 || true
echo "=== usb0 ==="
ip -4 addr show usb0 2>/dev/null | head -5 || true
