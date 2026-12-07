#!/usr/bin/env bash
set +e
export HOME=/home/sunrise
cd /home/sunrise
date

echo '=== pre: yield lease / clear stuck flags ==='
curl -s -m 1 -X POST http://127.0.0.1:8014/api/yield -H 'Content-Type: application/json' -d '{}' >/dev/null 2>&1 || true
curl -s -m 1 -X POST http://127.0.0.1:8015/api/arm -H 'Content-Type: application/json' -d '{"armed":false}' >/dev/null 2>&1 || true
rm -f /tmp/face_bpu_pause.flag /tmp/cup_seek_active.flag /tmp/mouth_open_alert.flag /tmp/mouth_handoff.flag /tmp/airbot_estop.flag 2>/dev/null || true

echo '=== kill stale cup ==='
OLD=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
if [ -n "$OLD" ]; then
  kill "$OLD" 2>/dev/null
  sleep 1
  kill -9 "$OLD" 2>/dev/null
fi
pkill -9 -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
rm -f /tmp/cup_stereo_distance.pid
sleep 0.5

echo '=== mouth check ==='
if ! pgrep -f '/home/sunrise/mouth_open_alert.py' >/dev/null; then
  echo 'mouth DEAD — restart with ROS'
  set +u
  source /opt/ros/humble/setup.bash 2>/dev/null || true
  source /opt/tros/humble/setup.bash 2>/dev/null || true
  source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
  set -u
  nohup python3 /home/sunrise/mouth_open_alert.py >/tmp/mouth_open_alert.log 2>&1 &
  echo "mouth_restarted=$!"
  sleep 2
else
  echo "mouth ALIVE pid=$(pgrep -f '/home/sunrise/mouth_open_alert.py' | head -1)"
fi

echo '=== resume face BPU if needed ==='
if [[ -x /home/sunrise/resume_face_bpu.sh ]]; then
  nohup bash /home/sunrise/resume_face_bpu.sh >/tmp/resume_face_on_seek_fix.log 2>&1 &
fi

echo '=== start cup ==='
: > /tmp/cup_stereo_distance.log
bash /home/sunrise/start_cup_seek.sh
sleep 2
NEW=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
echo "new_cup_pid=$NEW"
pgrep -af 'cup_stereo_distance.py' | head -3

for i in $(seq 1 40); do
  if grep -q 'cup_stereo_distance ready\|ready |' /tmp/cup_stereo_distance.log 2>/dev/null; then
    echo "ready_t=${i}s"
    break
  fi
  # also accept MJPEG up + status idle
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 1 http://127.0.0.1:8012/ || echo x)
  if [[ "$code" == "200" ]] && [[ -f /tmp/cup_seek_status.json ]]; then
    ph=$(python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")).get("phase"))' 2>/dev/null || echo ?)
    if [[ "$ph" == "idle" || "$ph" == "yolo" || "$ph" == "seek" ]]; then
      echo "status_ok_t=${i}s code=$code phase=$ph"
      break
    fi
  fi
  sleep 1
done

echo '=== post status ==='
echo -n '8011='
curl -s --max-time 2 http://127.0.0.1:8011/status || echo FAIL
echo
echo -n '8012='
curl -s -o /dev/null -w '%{http_code}\n' --max-time 2 http://127.0.0.1:8012/ || echo FAIL
echo 'cup_status:'
cat /tmp/cup_seek_status.json 2>/dev/null || echo NO
echo
echo 'procs:'
pgrep -af 'cup_stereo_distance|mouth_open_alert' | grep -v pgrep || true
echo 'flags:'
ls -la /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag 2>&1 | head -10
echo 'cup log ready lines:'
grep -E 'ready|IDLE|armed|preload|YOLO|waiting|attente' /tmp/cup_stereo_distance.log | tail -25
echo FIX_DONE
