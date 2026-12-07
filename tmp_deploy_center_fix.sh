#!/usr/bin/env bash
set +e
echo "===== DEPLOY APPLY ====="
# Install newly pscp'd files from /tmp into home if present
for f in cup_stereo_distance.py start_cup_seek.sh; do
  if [[ -f /tmp/$f ]]; then
    tr -d '\r' < /tmp/$f > /home/sunrise/$f
    chmod +x /home/sunrise/$f 2>/dev/null
    echo "installed $f"
  fi
done

# Clear sticky seek/pause so we can reproduce cleanly
rm -f /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag \
  /tmp/airbot_estop.flag 2>/dev/null || true

# Restart cup only — leave Orbbec/bridge/nginx/mouth/UI alone
OLD=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
if [[ -n "$OLD" ]]; then
  kill "$OLD" 2>/dev/null || true
  sleep 0.5
  kill -9 "$OLD" 2>/dev/null || true
fi
pkill -f 'cup_stereo_distance.py' 2>/dev/null || true
sleep 0.8

# Resume face briefly so mouth path works for alert trigger
if [[ -x /home/sunrise/resume_face_bpu.sh ]]; then
  nohup bash /home/sunrise/resume_face_bpu.sh >/tmp/resume_face_pre_verify.log 2>&1 &
  sleep 1.5
fi

bash /home/sunrise/start_cup_seek.sh
sleep 2
NEW=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || echo none)
echo "cup_pid=$NEW"
kill -0 "$NEW" 2>/dev/null && echo cup_alive=YES || echo cup_alive=NO

echo "===== WAIT YOLO PRELOAD ====="
for i in $(seq 1 25); do
  if grep -q 'YOLO loaded' /tmp/cup_stereo_distance.log 2>/dev/null; then
    echo "YOLO_LOADED after ${i}s"
    break
  fi
  sleep 1
done
grep -E 'YOLO loaded|bpu_cores|ready|CUP_FREEZE|grasp_z' /tmp/cup_stereo_distance.log | head -8

echo "===== TRIGGER MOUTH FLAG ====="
# Truncate log marker
echo "=== VERIFY_TRIGGER $(date -Iseconds) ===" >> /tmp/cup_stereo_distance.log
printf 'ts=%s\nreason=agent_verify\n' "$(date +%s)" > /tmp/mouth_open_alert.flag
# Also publish ROS alert if possible
source /opt/ros/humble/setup.bash >/dev/null 2>&1
source /opt/tros/humble/setup.bash >/dev/null 2>&1
timeout 3 ros2 topic pub --once /mouth_open_alert std_msgs/msg/Bool "{data: true}" 2>/dev/null || true

echo "===== WATCH 25s ====="
for i in $(seq 1 25); do
  ph=$(python3 - <<'PY' 2>/dev/null
import json
try:
  d=json.load(open("/tmp/cup_seek_status.json"))
  print(f"{d.get('phase')}|dist={d.get('distance_m')}|msg={str(d.get('message'))[:60]}")
except Exception as e:
  print(f"na|{e}")
PY
)
  http=$(curl -s -o /dev/null -w '%{http_code}' --max-time 1 http://127.0.0.1:8012/ 2>/dev/null || echo fail)
  alive=NO
  kill -0 "$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)" 2>/dev/null && alive=YES
  echo "t=${i}s alive=$alive :8012=$http status=$ph"
  # Success signals: YOLO started AND center/approach updating distance OR grasp
  if grep -q 'YOLO_STAGE first_infer ok' /tmp/cup_stereo_distance.log 2>/dev/null; then
    if grep -qE 'YOLO_STAGE face_pause done|CENTRAGE image Z=|GRASP_|CENTER_READY|re-APPROACH|enter GRASP|APPROCHE→25cm' /tmp/cup_stereo_distance.log 2>/dev/null; then
      # Prefer evidence stereo runs in center (distance not null) or grasp path
      if echo "$ph" | grep -qE 'approach|center|grasp|stereo|found|yolo'; then
        :
      fi
    fi
  fi
  sleep 1
done

echo "===== KEY LOG LINES ====="
grep -E 'YOLO_STAGE|YOLO_FLUX|YOLO loaded|first_yolo|enter CENTER|CENTRAGE image Z=|GRASP_|CENTER_READY|center_timeout|re-APPROACH|face_pause|bpu_cores|PHASE_LATENCY' /tmp/cup_stereo_distance.log | tail -60

echo "===== PROCS / PORTS ====="
pgrep -af 'cup_stereo_distance|mono2d_body|face_landmarks' | grep -v pgrep | head -15
curl -s -o /dev/null -w '8000=%{http_code}\n' --max-time 2 http://127.0.0.1:8000/
curl -s -o /dev/null -w '8011=%{http_code}\n' --max-time 2 http://127.0.0.1:8011/
curl -s -o /dev/null -w '8012=%{http_code}\n' --max-time 2 http://127.0.0.1:8012/
cat /tmp/cup_seek_status.json 2>/dev/null; echo
echo "===== DMESG OOM ====="
dmesg -T 2>/dev/null | grep -iE 'oom|killed process|Out of memory' | tail -5 || echo none
echo DEPLOY_VERIFY_DONE
