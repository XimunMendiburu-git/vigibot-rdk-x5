#!/bin/bash
set +e
export HOME=/home/sunrise
pkill -9 -f cup_stereo_distance.py 2>/dev/null
sleep 1
fuser -k 8012/tcp 2>/dev/null
sleep 0.5
rm -f /tmp/cup_stereo_distance.pid /tmp/mouth_open_alert.flag
pgrep -af cup_stereo || echo none
: > /tmp/cup_stereo_distance.log
bash /home/sunrise/start_cup_seek.sh
sleep 4
NEW=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
echo "pid=$NEW"
pgrep -af cup_stereo
ss -tlnp | grep 8012 || true
if [ -n "$NEW" ] && [ -d "/proc/$NEW" ]; then
  tr '\0' '\n' < /proc/$NEW/environ | grep -E 'AIRBOT_(GRASP_CONFIRM|CENTER_CONFIRM|GRASP_SETTLE|HOME_|APPROACH_TIMEOUT)' | sort
fi
for i in $(seq 1 20); do
  grep -q 'YOLO loaded' /tmp/cup_stereo_distance.log && break
  sleep 1
done
rm -f /tmp/mouth_open_alert.flag
tail -n 25 /tmp/cup_stereo_distance.log
cat /tmp/cup_seek_status.json; echo
echo CLEAN_OK
