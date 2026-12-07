#!/usr/bin/env bash
set +e
for f in cup_stereo_distance.py start_cup_seek.sh visual_servo.py; do
  if [[ -f /tmp/$f ]]; then
    if [[ $f == visual_servo.py ]]; then
      mkdir -p /home/sunrise/airbot
      tr -d '\r' < /tmp/$f > /home/sunrise/airbot/visual_servo.py
    else
      tr -d '\r' < /tmp/$f > /home/sunrise/$f
      chmod +x /home/sunrise/$f 2>/dev/null
    fi
    echo "installed $f"
  fi
done

rm -f /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag 2>/dev/null || true
OLD=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
[[ -n "$OLD" ]] && kill "$OLD" 2>/dev/null
pkill -f 'cup_stereo_distance.py' 2>/dev/null || true
sleep 1
bash /home/sunrise/start_cup_seek.sh
sleep 3
echo "pid=$(cat /tmp/cup_stereo_distance.pid)"
for i in $(seq 1 20); do
  grep -q 'YOLO loaded' /tmp/cup_stereo_distance.log && break
  sleep 1
done
grep -E 'ready|YOLO loaded|good_enough|grasp_z|bpu_cores' /tmp/cup_stereo_distance.log | head -6

echo "=== TRIGGER ==="
echo "===V2 $(date -Iseconds)===" >> /tmp/cup_stereo_distance.log
printf 'ts=%s\nreason=verify2\n' "$(date +%s)" > /tmp/mouth_open_alert.flag
source /opt/ros/humble/setup.bash >/dev/null 2>&1
source /opt/tros/humble/setup.bash >/dev/null 2>&1
timeout 3 ros2 topic pub --once /mouth_open_alert std_msgs/msg/Bool "{data: true}" 2>/dev/null || true

for i in $(seq 1 35); do
  ph=$(python3 - <<'PY'
import json
try:
  d=json.load(open("/tmp/cup_seek_status.json"))
  print(f"{d.get('phase')}|Z={d.get('distance_m')}|y={d.get('y_m')}|{str(d.get('message'))[:55]}")
except Exception as e:
  print(e)
PY
)
  alive=NO; kill -0 "$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)" 2>/dev/null && alive=YES
  echo "t=${i}s alive=$alive $ph"
  echo "$ph" | grep -q '^grasp|' && echo GRASP_REACHED && break
  sleep 1
done

echo "=== KEY ==="
grep -E 'YOLO_STAGE|enter CENTER|CENTER_GOOD|CENTER_READY|GRASP_|enter GRASP|center_timeout|re-APPROACH|YOLO_FLUX_KILLED|face_pause done|first_infer ok' /tmp/cup_stereo_distance.log | tail -40
curl -s -o /dev/null -w '8012=%{http_code} 8000=%{http_code}\n' --max-time 2 http://127.0.0.1:8012/ http://127.0.0.1:8000/ 2>/dev/null || true
curl -s -o /dev/null -w '8012=%{http_code}\n' --max-time 2 http://127.0.0.1:8012/
curl -s -o /dev/null -w '8000=%{http_code}\n' --max-time 2 http://127.0.0.1:8000/
cat /tmp/cup_seek_status.json; echo
echo V2_DONE
