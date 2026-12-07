#!/usr/bin/env bash
echo "=== mono2d ==="
pgrep -af 'mono2d_body_detection' | grep -v pgrep || echo 'NO_MONO2D'
echo "=== face kps ==="
pgrep -af 'face_landmarks_detection' | grep -v pgrep | head -3
echo "=== cup arm log ==="
grep -E 'max_vel0|arm ready|connected dry|FORCE_LIVE|Play-safe' /tmp/cup_stereo_distance.log | tail -20 || true
tail -30 /tmp/cup_stereo_distance.log
echo "=== mouth ratio proves landmarks ==="
curl -s --max-time 2 http://127.0.0.1:8011/status
echo
echo "VERIFY2_DONE"
