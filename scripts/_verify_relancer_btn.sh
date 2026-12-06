#!/bin/bash
set +e
echo "=== overlay Relancer markers ==="
curl -sS --max-time 3 http://127.0.0.1:8014/overlay.js \
  | grep -oE 'amu-restart|Relancer|/api/restart|class=.restart' | sort | uniq -c
echo "=== TogetheROS inject ==="
grep -nE 'airbot-manual-ui-inject|overlay.js' \
  /opt/tros/humble/lib/websocket/webservice/html/TogetheROS/index.html | head -10
echo "=== script present ==="
ls -la /home/sunrise/ui_restart_pipeline.sh
head -5 /home/sunrise/ui_restart_pipeline.sh
echo "=== POST /api/restart ==="
curl -sS --max-time 5 -X POST -H 'Content-Type: application/json' -d '{}' \
  http://127.0.0.1:8014/api/restart
echo
sleep 2
echo "=== restart spawn check ==="
pgrep -af ui_restart_pipeline | head -5
echo "=== log tail ==="
tail -12 /tmp/ui_restart_pipeline.log 2>/dev/null || echo no_log
echo "=== guide/cup still in overlay ==="
curl -sS --max-time 2 http://127.0.0.1:8014/overlay.js \
  | grep -oE 'amu-fd|Guide main|amu-cup-start|Cup start|amu-estop' | sort -u
echo "=== ports ==="
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
