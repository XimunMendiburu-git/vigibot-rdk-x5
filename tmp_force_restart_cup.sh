#!/bin/bash
set +e
export HOME=/home/sunrise
cd /home/sunrise

echo "=== force restart cup with new code ==="
date
# Best-effort yield so arm lease isn't stuck after kill.
curl -s -m 1 -X POST http://127.0.0.1:8014/api/yield -H 'Content-Type: application/json' -d '{}' >/dev/null 2>&1 || true

OLD=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
echo "old_pid=$OLD phase=$(python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")).get("phase"))' 2>/dev/null)"
if [ -n "$OLD" ]; then
  kill "$OLD" 2>/dev/null
  sleep 1
  kill -9 "$OLD" 2>/dev/null
fi
pkill -9 -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null
pkill -9 -f 'python3 /home/sunrise/cup_stereo_distance.py' 2>/dev/null
rm -f /tmp/cup_stereo_distance.pid
sleep 0.8

# Ensure installed files present
test -f /home/sunrise/airbot/visual_servo.py
grep -q 'AIRBOT_GRASP_CONFIRM_N", 2)' /home/sunrise/airbot/visual_servo.py && echo confirm_default_2_ok
grep -q '_log_phase_latency' /home/sunrise/cup_stereo_distance.py && echo phase_latency_ok
grep -q 'AIRBOT_GRASP_SETTLE_S", 0.25)' /home/sunrise/airbot/grasp_sequence.py && echo settle_ok
rm -f /home/sunrise/airbot/__pycache__/*.pyc 2>/dev/null

: > /tmp/cup_stereo_distance.log
bash /home/sunrise/start_cup_seek.sh
sleep 3
NEW=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
echo "new_pid=$NEW"
pgrep -af cup_stereo_distance | head -5
if [ -n "$NEW" ] && [ -d "/proc/$NEW" ]; then
  echo "=== env ==="
  tr '\0' '\n' < /proc/$NEW/environ | grep -E 'AIRBOT_(GRASP_CONFIRM|CENTER_CONFIRM|GRASP_SETTLE|GRASP_STEP|HOME_|APPROACH_TIMEOUT)' | sort
fi
for i in $(seq 1 25); do
  if grep -q 'cup_stereo_distance ready' /tmp/cup_stereo_distance.log; then
    echo ready_t=$i
    break
  fi
  sleep 1
done
tail -n 40 /tmp/cup_stereo_distance.log
echo "=== status ==="
cat /tmp/cup_seek_status.json; echo
echo FORCE_RESTART_DONE
