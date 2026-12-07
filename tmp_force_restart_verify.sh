#!/usr/bin/env bash
set +e
for f in cup_stereo_distance.py start_cup_seek.sh; do
  tr -d '\r' < /tmp/$f > /home/sunrise/$f
  chmod +x /home/sunrise/$f 2>/dev/null
  echo installed_$f
done
mkdir -p /home/sunrise/airbot
tr -d '\r' < /tmp/visual_servo.py > /home/sunrise/airbot/visual_servo.py
echo installed_visual_servo

# Hard stop cup
pkill -9 -f 'cup_stereo_distance.py' 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag
sleep 1
pgrep -af cup_stereo_distance | grep -v pgrep && echo STILL_UP || echo CUP_STOPPED

bash /home/sunrise/start_cup_seek.sh
sleep 2
PID=$(cat /tmp/cup_stereo_distance.pid)
echo NEW_PID=$PID
kill -0 "$PID" && echo ALIVE || echo DEAD

for i in $(seq 1 20); do
  if grep -q 'good_enough=2.5' /tmp/cup_stereo_distance.log 2>/dev/null; then
    echo "NEW_CODE after ${i}s"
    break
  fi
  sleep 1
done
grep -E 'ready \|' /tmp/cup_stereo_distance.log | tail -1
grep -E 'YOLO loaded' /tmp/cup_stereo_distance.log | tail -1

echo "=== TRIGGER ==="
printf 'ts=%s\nreason=force_verify\n' "$(date +%s)" > /tmp/mouth_open_alert.flag
source /opt/ros/humble/setup.bash >/dev/null 2>&1
source /opt/tros/humble/setup.bash >/dev/null 2>&1
timeout 3 ros2 topic pub --once /mouth_open_alert std_msgs/msg/Bool "{data: true}" 2>/dev/null || true

saw_center=0
for i in $(seq 1 40); do
  ph=$(python3 - <<'PY'
import json
try:
  d=json.load(open("/tmp/cup_seek_status.json"))
  print(f"{d.get('phase')}|Z={d.get('distance_m')}|y={d.get('y_m')}|{str(d.get('message'))[:50]}")
except Exception as e:
  print("err", e)
PY
)
  alive=NO; kill -0 "$PID" 2>/dev/null && alive=YES
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 1 http://127.0.0.1:8012/ || echo x)
  echo "t=${i}s alive=$alive :8012=$code $ph"
  echo "$ph" | grep -q '^center|' && saw_center=1
  if echo "$ph" | grep -qE '^grasp|'; then
    echo GRASP_OK
    break
  fi
  if echo "$ph" | grep -q 'CENTER_GOOD\|GRASP_ALLOWED\|PRISE'; then
    echo GRASP_MSG
  fi
  sleep 1
done

echo "=== KEY ==="
grep -E 'YOLO_STAGE|face_pause done|first_infer ok|enter CENTER|CENTER_GOOD|CENTER_READY|GRASP_|enter GRASP|center_timeout|re-APPROACH|YOLO_FLUX_KILLED|good_enough' /tmp/cup_stereo_distance.log | tail -50
echo "saw_center=$saw_center"
curl -s -o /dev/null -w 'final_8012=%{http_code}\n' --max-time 2 http://127.0.0.1:8012/
curl -s -o /dev/null -w 'final_8000=%{http_code}\n' --max-time 2 http://127.0.0.1:8000/
kill -0 "$PID" 2>/dev/null && echo FINAL_ALIVE || echo FINAL_DEAD
cat /tmp/cup_seek_status.json; echo
echo FORCE_DONE
