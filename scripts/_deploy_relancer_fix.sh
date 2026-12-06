#!/bin/bash
set +e
AIR="${AIRBOT_ROOT:-/home/sunrise/vigibot-airbot}"

tr -d '\r' </tmp/ui_restart_pipeline.sh >/home/sunrise/ui_restart_pipeline.sh
chmod +x /home/sunrise/ui_restart_pipeline.sh
cp -a /home/sunrise/ui_restart_pipeline.sh "$AIR/scripts/ui_restart_pipeline.sh" 2>/dev/null || true

# Stale flock held by Orbbec children that inherited FD 9 — new inode unblocks Relancer.
rm -f /tmp/ui_restart_pipeline.lock
: >/tmp/ui_restart_pipeline.lock
chmod 666 /tmp/ui_restart_pipeline.lock

echo "=== confirm Relancer in :8014 overlay ==="
curl -sS --max-time 3 http://127.0.0.1:8014/overlay.js \
  | grep -oE 'amu-restart|Relancer|/api/restart' | sort | uniq -c

echo "=== POST /api/restart (expect 200 + real begin) ==="
BEFORE=$(wc -l </tmp/ui_restart_pipeline.log 2>/dev/null || echo 0)
curl -sS --max-time 5 -X POST -H 'Content-Type: application/json' -d '{}' \
  http://127.0.0.1:8014/api/restart
echo
sleep 3
echo "=== new log lines ==="
tail -n +$((BEFORE + 1)) /tmp/ui_restart_pipeline.log 2>/dev/null | head -25
echo "=== flock holders (should be Relancer script only briefly) ==="
fuser /tmp/ui_restart_pipeline.lock 2>&1 || true
pgrep -af ui_restart_pipeline | grep -v pgrep | head -5 || true
echo "=== ports ==="
ss -ltn | grep -E ':8000|:8011|:8014' || true
