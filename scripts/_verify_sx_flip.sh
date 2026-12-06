#!/bin/bash
set -e
sleep 1
echo "=== ports ==="
ss -ltn | grep -E '8012|8014|8000' || true
echo "=== cup ready lines ==="
grep -E 'AIRBOT ready|S=\(' /tmp/cup_stereo_distance.log | tail -10 || true
echo "=== cup env ==="
PID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
if [ -z "$PID" ]; then PID=$(pgrep -f cup_stereo_distance.py | head -1); fi
echo "cup_pid=$PID"
if [ -n "$PID" ] && [ -r "/proc/$PID/environ" ]; then
  tr '\0' '\n' < "/proc/$PID/environ" | grep -E 'AIRBOT_CAM_S|AIRBOT_R_TCP|AIRBOT_CAM_MODE' || true
fi
echo "=== ui env ==="
UPID=$(cat /tmp/airbot_manual_ui.pid 2>/dev/null || true)
if [ -z "$UPID" ]; then UPID=$(pgrep -f airbot_manual_ui.py | head -1); fi
echo "ui_pid=$UPID"
if [ -n "$UPID" ] && [ -r "/proc/$UPID/environ" ]; then
  tr '\0' '\n' < "/proc/$UPID/environ" | grep -E 'AIRBOT_CAM_S|AIRBOT_R_TCP|AIRBOT_CAM_MODE' || true
fi
echo "=== ui status ==="
curl -sS --max-time 3 http://127.0.0.1:8014/api/status || echo "UI_STATUS_FAIL"
echo
echo "=== ui log ==="
tail -20 /tmp/airbot_manual_ui.log 2>/dev/null || true
echo DONE
