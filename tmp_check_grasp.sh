#!/usr/bin/env bash
set +e
echo "=== status ==="
cat /tmp/cup_seek_status.json; echo
echo "=== grasp/center last 50 ==="
grep -E 'GRASP_|CENTER_READY|CENTER_HOLD|CENTER_GOOD|enter GRASP|re-APPROACH|center_timeout|Z drift|blocked|PHASE_LATENCY|YOLO_FLUX_KILLED' /tmp/cup_stereo_distance.log | tail -50
echo "=== alive ==="
pgrep -af cup_stereo_distance | grep -v pgrep
curl -s -o /dev/null -w '8012=%{http_code}\n' --max-time 2 http://127.0.0.1:8012/
echo DONE
