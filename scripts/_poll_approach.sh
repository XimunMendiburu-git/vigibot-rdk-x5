#!/usr/bin/env bash
for i in 1 2 3 4 5 6 7 8; do
  s=$(curl -sS --max-time 2 http://127.0.0.1:8013/status 2>/dev/null || echo '{}')
  echo "t=${i} $s"
  sleep 2
done
echo "=== log ==="
grep -E 'AIRBOT ready|phase|PTP|connect|arm\(|DRY|servo' /tmp/mouth_approach_ptp.log | tail -50