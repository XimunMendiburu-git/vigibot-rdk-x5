#!/bin/bash
set +e
export HOME=/home/sunrise
echo "=== redeploy cup_stereo (stereo demote fix) ==="
cp -f /tmp/_deploy_cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
sed -i 's/\r$//' /home/sunrise/cup_stereo_distance.py
python3 -m py_compile /home/sunrise/cup_stereo_distance.py && echo SYNTAX_OK
grep -n 'Never demote an active motion' /home/sunrise/cup_stereo_distance.py | head -2

# Wait briefly if near grasp finish; else force restart.
ph=$(python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")).get("phase","?"))' 2>/dev/null || echo '?')
echo "phase_before=$ph"
curl -s -m 1 -X POST http://127.0.0.1:8014/api/yield -H 'Content-Type: application/json' -d '{}' >/dev/null 2>&1 || true
OLD=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
if [ -n "$OLD" ]; then kill "$OLD" 2>/dev/null; sleep 0.8; kill -9 "$OLD" 2>/dev/null; fi
pkill -9 -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null
rm -f /tmp/cup_stereo_distance.pid /tmp/mouth_open_alert.flag
sleep 0.5
: > /tmp/cup_stereo_distance.log
bash /home/sunrise/start_cup_seek.sh
sleep 3
NEW=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
echo "new_pid=$NEW"
for i in $(seq 1 20); do
  grep -q 'cup_stereo_distance ready' /tmp/cup_stereo_distance.log && break
  sleep 1
done
# Wait YOLO preload so a stale mouth flag doesn't charge latency with bin load.
for i in $(seq 1 25); do
  grep -q 'YOLO loaded' /tmp/cup_stereo_distance.log && break
  sleep 1
done
# Clear any mouth flag that arrived during boot.
rm -f /tmp/mouth_open_alert.flag
tail -n 25 /tmp/cup_stereo_distance.log
cat /tmp/cup_seek_status.json; echo
echo REDEPLOY_OK
