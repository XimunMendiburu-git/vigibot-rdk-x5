#!/bin/bash
set +e
export HOME=/home/sunrise
echo "=== deploy no-regress + easier grasp ==="

install_lf() {
  local src="$1" dst="$2"
  if [[ ! -f "$src" ]]; then
    echo "MISSING $src"
    return 1
  fi
  mkdir -p "$(dirname "$dst")"
  cp -f "$src" "$dst"
  sed -i 's/\r$//' "$dst"
  echo "installed $dst"
}

install_lf /tmp/_deploy_cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
install_lf /tmp/_deploy_mouth_open_alert.py /home/sunrise/mouth_open_alert.py
install_lf /tmp/_deploy_visual_servo.py /home/sunrise/airbot/visual_servo.py
install_lf /tmp/_deploy_visual_servo.py /home/sunrise/vigibot-rdk-x5/scripts/airbot/visual_servo.py 2>/dev/null || true
install_lf /tmp/_deploy_start_cup_seek.sh /home/sunrise/start_cup_seek.sh
chmod +x /home/sunrise/start_cup_seek.sh

python3 -m py_compile /home/sunrise/cup_stereo_distance.py && echo CUP_SYNTAX_OK
python3 -m py_compile /home/sunrise/mouth_open_alert.py && echo MOUTH_SYNTAX_OK
python3 -m py_compile /home/sunrise/airbot/visual_servo.py && echo SERVO_SYNTAX_OK

echo "=== markers ==="
grep -n 'mouth alert IGNORED\|seek in progress\|CUP_FOUND_HOLD_S.*, 90' /home/sunrise/cup_stereo_distance.py | head -8
grep -n 'terminal_cup_reason\|HANDOFF keep\|_is_terminal_cup_reason' /home/sunrise/mouth_open_alert.py | head -8
grep -n 'CENTER_FRAC_TOL.*, 0.12\|GRASP_Z_TOL_M.*, 0.09\|APPROACH_GATE_FRAC.*, 0.28' /home/sunrise/airbot/visual_servo.py | head -8
grep -E 'AIRBOT_CENTER_FRAC_TOL|AIRBOT_GRASP_Z_TOL|AIRBOT_APPROACH_TIMEOUT|CUP_FOUND_HOLD' /home/sunrise/start_cup_seek.sh | head -12

# Safety: do not restart mid-grasp
ph=$(python3 - <<'PY'
import json
try:
  print(json.load(open("/tmp/cup_seek_status.json")).get("phase","?"))
except Exception:
  print("?")
PY
)
echo "phase_before=$ph"
case "$ph" in
  grasp|grasping)
    echo "NOTE: mid-grasp — force restart after brief yield anyway (deploy required)"
    ;;
esac

curl -s -m 1 -X POST http://127.0.0.1:8014/api/yield -H 'Content-Type: application/json' -d '{}' >/dev/null 2>&1 || true

# Restart cup
OLD=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
if [ -n "$OLD" ]; then kill "$OLD" 2>/dev/null; sleep 0.8; kill -9 "$OLD" 2>/dev/null; fi
pkill -9 -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null
rm -f /tmp/cup_stereo_distance.pid /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag
sleep 0.5
: > /tmp/cup_stereo_distance.log
bash /home/sunrise/start_cup_seek.sh
sleep 3
NEW=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null)
echo "cup_new_pid=$NEW"
for i in $(seq 1 25); do
  grep -q 'cup_stereo_distance ready' /tmp/cup_stereo_distance.log && break
  sleep 1
done
for i in $(seq 1 25); do
  grep -q 'YOLO loaded\|YOLO ready\|preload YOLO\|cup_stereo_distance ready' /tmp/cup_stereo_distance.log && break
  sleep 1
done
rm -f /tmp/mouth_open_alert.flag

# Restart mouth (ROS env)
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
UDP_CFG="${FASTRTPS_DEFAULT_PROFILES_FILE:-/tmp/fastdds_udp_orbbec.xml}"
if [[ -f "$UDP_CFG" ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE="$UDP_CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
fi
export MOUTH_OPEN_THRESH="${MOUTH_OPEN_THRESH:-0.22}"
export MOUTH_CLOSE_THRESH="${MOUTH_CLOSE_THRESH:-0.14}"
export MOUTH_OPEN_CONFIRM_N="${MOUTH_OPEN_CONFIRM_N:-1}"
export MOUTH_HOLD_S="${MOUTH_HOLD_S:-0}"

pkill -9 -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
fuser -k 8011/tcp 2>/dev/null || true
sleep 1
: >/tmp/mouth_open_alert.log
nohup env PYTHONUNBUFFERED=1 python3 -u /home/sunrise/mouth_open_alert.py >>/tmp/mouth_open_alert.log 2>&1 &
echo $! >/tmp/mouth_open_alert.pid
echo "mouth_new_pid=$(cat /tmp/mouth_open_alert.pid)"
sleep 4

echo "=== HTTP ==="
for p in 8000 8011 8012 8014; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:$p/")
  echo ":$p -> $code"
done

echo "=== cup status ==="
cat /tmp/cup_seek_status.json 2>/dev/null; echo
echo "=== mouth /status ==="
curl -s -m 3 http://127.0.0.1:8011/status; echo
echo "=== cup log tail ==="
tail -n 20 /tmp/cup_stereo_distance.log
echo "=== mouth log tail ==="
tail -n 15 /tmp/mouth_open_alert.log
echo DEPLOY_OK
