#!/bin/bash
set +e
for i in $(seq 1 40); do
  if grep -q 'UI restart done' /tmp/ui_restart_pipeline.log 2>/dev/null; then
    # only count a done line after our begin at 02:03:58
    if awk '/UI restart begin/ {b=1} b && /UI restart done/ {ok=1} END{exit ok?0:1}' /tmp/ui_restart_pipeline.log; then
      # ensure the latest done is after latest begin
      LAST_BEGIN=$(grep -n 'UI restart begin' /tmp/ui_restart_pipeline.log | tail -1 | cut -d: -f1)
      LAST_DONE=$(grep -n 'UI restart done' /tmp/ui_restart_pipeline.log | tail -1 | cut -d: -f1)
      if [ -n "$LAST_BEGIN" ] && [ -n "$LAST_DONE" ] && [ "$LAST_DONE" -gt "$LAST_BEGIN" ]; then
        echo "DONE after ${i}0s begin_line=$LAST_BEGIN done_line=$LAST_DONE"
        break
      fi
    fi
  fi
  echo "wait $i … $(tail -1 /tmp/ui_restart_pipeline.log 2>/dev/null)"
  sleep 5
done
echo "=== tail log ==="
tail -30 /tmp/ui_restart_pipeline.log
echo "=== ports ==="
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
echo "=== HTTP ==="
for u in \
  'http://127.0.0.1:8000/TogetheROS/' \
  'http://127.0.0.1:8011/' \
  'http://127.0.0.1:8014/' \
  'http://127.0.0.1:8014/overlay.js'
do
  code=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' "$u" || echo 000)
  echo "$code $u"
done
echo "=== Relancer still in overlay ==="
curl -sS --max-time 2 http://127.0.0.1:8014/overlay.js \
  | grep -oE 'amu-restart|Relancer|Guide main|Cup start|amu-fd' | sort -u
echo "=== inject ==="
grep -n airbot-manual-ui-inject \
  /opt/tros/humble/lib/websocket/webservice/html/TogetheROS/index.html | head -4
echo "=== flock after done ==="
fuser /tmp/ui_restart_pipeline.lock 2>&1 || echo "(no holders — good)"
