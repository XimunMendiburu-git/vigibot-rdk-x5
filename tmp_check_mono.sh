#!/usr/bin/env bash
echo "=== precise procs ==="
ps -ef | grep -E 'mono2d_body_detection|mono2d_watchdog|face_landmarks_detection|gemini_bridge|websocket' | grep -v grep || true
echo "=== pause flag ==="
ls -l /tmp/face_bpu_pause.flag 2>&1 || echo 'no pause flag'
echo "=== mono log ==="
tail -30 /tmp/mono2d_body.log 2>&1 || true
echo "=== mouth live ratios ==="
for i in 1 2 3 4 5; do
  curl -s --max-time 1 http://127.0.0.1:8011/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get("ratio"), d.get("state"), d.get("open"))'
  sleep 1
done
echo "CHECK_DONE"
