#!/usr/bin/env bash
set -euo pipefail
echo "=== before ==="
ls -l /tmp/face_bpu_pause.flag 2>&1 || echo 'no pause'
ps -ef | grep -E 'mono2d_body_detection' | grep -v grep | grep -v hobot_mono2d || echo 'no mono2d binary'

# Clear sticky pause left after cup handoff/idle so mouth keypoints resume.
rm -f /tmp/face_bpu_pause.flag
echo "removed face_bpu_pause.flag"

# Wait for watchdog to respawn mono2d
for i in $(seq 1 20); do
  if ps -ef | grep -E '/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection' | grep -v grep >/dev/null; then
    echo "mono2d_up after ${i}s"
    break
  fi
  sleep 1
done

ps -ef | grep -E 'mono2d_body_detection|mono2d_watchdog' | grep -v grep | grep -v hobot_mono2d || true
echo "=== mouth ratios after unpause ==="
sleep 3
for i in 1 2 3 4 5 6; do
  curl -s --max-time 1 http://127.0.0.1:8011/status | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get("ratio"), d.get("state"), d.get("open"), d.get("ts"))'
  sleep 1
done
echo "=== websocket still keypoints ON ==="
pgrep -af 'websocket_only_show_image:=False' || true
echo "UNPAUSE_DONE"
