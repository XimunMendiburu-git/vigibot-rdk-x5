#!/bin/bash
set +e
echo "=== wait for soft_reface / face start to finish ==="
for i in $(seq 1 40); do
  if pgrep -af 'tmp_soft_reface|start_face_landmarks' >/tmp/_face_wait.pids 2>/dev/null; then
    n=$(wc -l </tmp/_face_wait.pids)
    # ignore our own grep line
    if grep -E 'tmp_soft_reface|start_face_landmarks_gemini' /tmp/_face_wait.pids | grep -v wait_face >/dev/null; then
      echo "t=$i still starting face…"
      sleep 2
      continue
    fi
  fi
  break
done
echo "=== face ports / procs ==="
ss -tlnp 2>/dev/null | grep -E ':(8011|8080|8000)\b' || true
pgrep -af 'mouth_open|gemini_bridge|websocket|face_landmarks|mono2d' | head -20
echo "=== run deploy ==="
sed -i 's/\r$//' /tmp/tmp_deploy_phase_latency.sh
bash /tmp/tmp_deploy_phase_latency.sh
echo "=== wait cup ready ==="
for i in $(seq 1 30); do
  if grep -q 'cup_stereo_distance ready' /tmp/cup_stereo_distance.log 2>/dev/null; then
    echo "ready at t=$i"
    break
  fi
  sleep 1
done
# Also wait YOLO loaded if preloading
for i in $(seq 1 20); do
  if grep -qE 'YOLO loaded|YOLO kept|PHASE_LATENCY|LATENCY' /tmp/cup_stereo_distance.log 2>/dev/null; then
    break
  fi
  # ready banner is enough if no preload race
  grep -q 'cup_stereo_distance ready' /tmp/cup_stereo_distance.log && break
  sleep 1
done
echo "=== verify code defaults + env ==="
python3 - <<'PY'
import re, sys
sys.path.insert(0, "/home/sunrise")
from airbot.visual_servo import EyeInHandServo
from airbot.grasp_sequence import GraspSequence
# Don't connect arm — just check defaults by reading source
vs = open("/home/sunrise/airbot/visual_servo.py", encoding="utf-8").read()
gs = open("/home/sunrise/airbot/grasp_sequence.py", encoding="utf-8").read()
dr = open("/home/sunrise/airbot/driver.py", encoding="utf-8").read()
cs = open("/home/sunrise/cup_stereo_distance.py", encoding="utf-8").read()
print("confirm_defaults", re.findall(r'AIRBOT_GRASP_CONFIRM_N",\s*(\d+)', vs), re.findall(r'AIRBOT_CENTER_CONFIRM_N",\s*(\d+)', vs))
print("settle", re.findall(r'AIRBOT_GRASP_SETTLE_S",\s*([0-9.]+)', gs), "step_pause", re.findall(r'AIRBOT_GRASP_STEP_PAUSE_S",\s*([0-9.]+)', gs))
print("home_vel", re.findall(r'AIRBOT_HOME_MAX_VEL",\s*([0-9.]+)', dr))
print("phase_latency_helper", "PHASE_LATENCY" in cs and "_log_phase_latency" in cs)
print("keep_arm", "KEEP gRPC connection" in cs)
PY
NEW=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
echo "pid=$NEW"
if [ -n "$NEW" ] && [ -d "/proc/$NEW" ]; then
  tr '\0' '\n' < /proc/$NEW/environ | grep -E 'AIRBOT_(GRASP_CONFIRM|CENTER_CONFIRM|GRASP_SETTLE|GRASP_STEP|HOME_|APPROACH_TIMEOUT)' | sort
fi
echo "=== log ==="
tail -n 50 /tmp/cup_stereo_distance.log
echo "=== status ==="
cat /tmp/cup_seek_status.json; echo
echo ALL_DONE
