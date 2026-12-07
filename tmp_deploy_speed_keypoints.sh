#!/usr/bin/env bash
# Deploy modest arm speed-up + face keypoints overlay (websocket only_show_image=False).
# Keep PUSH 0.70, mouth hold_s=0 / open=0.22. Prefer keep Orbbec; careful face restart.
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_speed_keypoints BEGIN ===="

install_lf() {
  local src="$1" dst="$2"
  [ -f "$src" ] || { echo "MISSING $src"; return 1; }
  mkdir -p "$(dirname "$dst")"
  tr -d '\r' <"$src" >"${dst}.lf"
  mv "${dst}.lf" "$dst"
  echo "installed $dst"
}

install_lf /tmp/_deploy_start_face_landmarks_gemini.sh /home/sunrise/start_face_landmarks_gemini.sh
chmod +x /home/sunrise/start_face_landmarks_gemini.sh
install_lf /tmp/_deploy_cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
install_lf /tmp/_deploy_start_cup_seek.sh /home/sunrise/start_cup_seek.sh
chmod +x /home/sunrise/start_cup_seek.sh
install_lf /tmp/_deploy_driver.py /home/sunrise/airbot/driver.py
install_lf /tmp/_deploy_driver.py "$AIR/scripts/airbot/driver.py" || true
install_lf /tmp/_deploy_visual_servo.py /home/sunrise/airbot/visual_servo.py
install_lf /tmp/_deploy_visual_servo.py "$AIR/scripts/airbot/visual_servo.py" || true
install_lf /tmp/_deploy_grasp_sequence.py /home/sunrise/airbot/grasp_sequence.py
install_lf /tmp/_deploy_grasp_sequence.py "$AIR/scripts/airbot/grasp_sequence.py" || true

python3 -m py_compile /home/sunrise/cup_stereo_distance.py && echo CUP_OK
python3 -m py_compile /home/sunrise/airbot/driver.py && echo DRIVER_OK
python3 -m py_compile /home/sunrise/airbot/visual_servo.py && echo VS_OK
python3 -m py_compile /home/sunrise/airbot/grasp_sequence.py && echo GS_OK

grep -q 'websocket_only_show_image:=False' /home/sunrise/start_face_landmarks_gemini.sh
grep -q 'AIRBOT_HOME_MAX_VEL=.*0\.80' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_SERVO_MAX_STEP_M=.*0\.016' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_CART_MAX_STEP_M=.*0\.018' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRIPPER_SPEED_MMS=.*65' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_PUSH_M=.*0\.70' /home/sunrise/start_cup_seek.sh
grep -q '0\.80, 0\.80, 0\.80, 0\.98, 1\.15, 1\.15, 1\.26' /home/sunrise/cup_stereo_distance.py
grep -q 'AIRBOT_HOME_MAX_VEL", 0.80)' /home/sunrise/airbot/driver.py
grep -q 'AIRBOT_SERVO_MAX_STEP_M", 0.016)' /home/sunrise/airbot/visual_servo.py
grep -q 'AIRBOT_GRASP_CHUNK_M", 0.032)' /home/sunrise/airbot/grasp_sequence.py
echo "LOCAL_MARKERS_OK"

# --- Face: prefer light websocket flip if stack already healthy; else full gemini start ---
ORBBEC_OK=0
if pgrep -f 'component_container|orbbec|Gemini' >/dev/null 2>&1; then
  ORBBEC_OK=1
fi
echo "orbbec_alive=$ORBBEC_OK"

FACE_ALIVE=0
if pgrep -f 'face_landmarks_detection' >/dev/null 2>&1 \
  && pgrep -f 'mono2d_body_detection' >/dev/null 2>&1 \
  && pgrep -f 'gemini_bridge_960' >/dev/null 2>&1; then
  FACE_ALIVE=1
fi
echo "face_alive=$FACE_ALIVE"

set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
if [[ -f /tmp/fastdds_udp_orbbec.xml ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
fi

if [[ "$FACE_ALIVE" == "1" ]]; then
  echo "=== light restart: websocket only (keypoints ON) ==="
  for pid in $(pgrep -f '/opt/tros/humble/lib/websocket/websocket' || true); do
    kill -9 "$pid" 2>/dev/null || true
  done
  for pid in $(pgrep -f 'ros2 launch websocket' || true); do
    kill -9 "$pid" 2>/dev/null || true
  done
  fuser -k 8000/tcp 2>/dev/null || true
  sleep 1
  nohup ros2 launch websocket websocket.launch.py \
    websocket_image_topic:=/image \
    websocket_smart_topic:=/hobot_face_landmarks_detection \
    websocket_only_show_image:=False \
    websocket_output_fps:=8 \
    >/tmp/websocket_keypoints.log 2>&1 &
  echo $! >/tmp/websocket.pid
  sleep 3
else
  echo "=== full face stack restart (keeps Orbbec) ==="
  # Preserve mouth defaults expected by user.
  export MOUTH_HOLD_S=0
  export MOUTH_OPEN_THRESH=0.22
  export FACE_DUMP_RENDER=0
  nohup bash /home/sunrise/start_face_landmarks_gemini.sh >/tmp/face_start_speed_kps.log 2>&1 &
  echo $! >/tmp/face_start_speed_kps.pid
  # Wait for websocket / mouth
  for i in $(seq 1 36); do
    if pgrep -f 'websocket_only_show_image:=False' >/dev/null 2>&1 \
      || pgrep -af 'ros2 launch websocket' | grep -q 'only_show_image:=False'; then
      break
    fi
    # also accept running websocket binary after launch
    if ss -ltn 2>/dev/null | grep -q ':8000'; then
      sleep 2
      break
    fi
    sleep 5
  done
fi

echo "=== websocket cmdline ==="
pgrep -af 'websocket' | grep -v grep || true
ps -ef | grep -E 'websocket_only_show_image|websocket.launch' | grep -v grep || true

# --- Cup/airbot restart with new speeds (if not already restarted by face start) ---
echo "=== restart cup seek with new speed env ==="
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/airbot_estop.flag
: >/tmp/cup_stereo_distance.log

unset AIRBOT_SERVO_MAX_STEP_M AIRBOT_FOLLOW_MAX_STEP_M AIRBOT_CART_MAX_STEP_M \
  AIRBOT_HOME_MAX_VEL AIRBOT_HOME_ACCEL AIRBOT_HOME_VEL_SCALE \
  AIRBOT_GRIPPER_SPEED_MMS AIRBOT_CENTER_MAX_STEP_M AIRBOT_GRASP_CHUNK_M || true
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_GRASP_PUSH_M=0.70
export AIRBOT_GRASP_RETREAT_M=0.70
export AIRBOT_GRASP_PUSH_MAX_M=0.95
export AIRBOT_SERVO_MAX_STEP_M=0.016
export AIRBOT_FOLLOW_MAX_STEP_M=0.016
export AIRBOT_CART_MAX_STEP_M=0.018
export AIRBOT_HOME_MAX_VEL=0.80
export AIRBOT_HOME_ACCEL=0.40
export AIRBOT_HOME_VEL_SCALE=0.65
export AIRBOT_GRIPPER_SPEED_MMS=65
export AIRBOT_CENTER_MAX_STEP_M=0.012
export AIRBOT_GRASP_CHUNK_M=0.032
export MOUTH_HOLD_S=0
export MOUTH_OPEN_THRESH=0.22
# Prefer sequential cup via face stack env if mouth required; keep existing Orbbec.
export CUP_REQUIRE_MOUTH="${CUP_REQUIRE_MOUTH:-1}"
export CUP_FREEZE_FACE=1
export CUP_START_GEMINI_AT_BOOT=0
bash /home/sunrise/start_cup_seek.sh
sleep 4
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "cup_pid=$PID"

echo "=== arm speed env ==="
tr '\0' '\n' < /proc/$PID/environ | grep -E \
  'AIRBOT_SERVO_MAX|AIRBOT_FOLLOW_MAX|AIRBOT_CART_MAX|AIRBOT_HOME_|AIRBOT_GRIPPER_SPEED|AIRBOT_CENTER_MAX|AIRBOT_GRASP_CHUNK|AIRBOT_GRASP_PUSH' \
  | sort

python3 - <<'PY'
pid=open("/tmp/cup_stereo_distance.pid").read().strip()
raw=open(f"/proc/{pid}/environ","rb").read().split(b"\0")
d={}
for x in raw:
  if b"=" in x:
    k,v=x.split(b"=",1); d[k.decode()]=v.decode()
checks={
  "AIRBOT_SERVO_MAX_STEP_M":"0.016",
  "AIRBOT_FOLLOW_MAX_STEP_M":"0.016",
  "AIRBOT_CART_MAX_STEP_M":"0.018",
  "AIRBOT_HOME_MAX_VEL":"0.80",
  "AIRBOT_HOME_ACCEL":"0.40",
  "AIRBOT_HOME_VEL_SCALE":"0.65",
  "AIRBOT_GRIPPER_SPEED_MMS":"65",
  "AIRBOT_CENTER_MAX_STEP_M":"0.012",
  "AIRBOT_GRASP_CHUNK_M":"0.032",
  "AIRBOT_GRASP_PUSH_M":"0.70",
}
for k,exp in checks.items():
  got=d.get(k)
  assert got==exp, (k,got,exp)
print(f"PROOF_SPEED_ENV OK PID={pid}")
for k,exp in checks.items():
  print(f"  {k}={exp}")
PY

# Verify cup joint defaults in code path
python3 - <<'PY'
import importlib.util, os, sys
sys.path.insert(0, "/home/sunrise")
# Load grab limits via cup module helpers without starting ROS node fully:
src=open("/home/sunrise/cup_stereo_distance.py",encoding="utf-8").read()
assert "0.80, 0.80, 0.80, 0.98, 1.15, 1.15, 1.26" in src
assert 'AIRBOT_GRIPPER_SPEED_MMS", 65.0)' in src or "AIRBOT_GRIPPER_SPEED_MMS\", 65.0)" in src
print("CUP_MAX_VEL_DEFAULTS_OK")
PY

echo "=== verify websocket only_show_image=False ==="
WS_LINE=$(pgrep -af 'websocket' | tr '\n' ' ' || true)
echo "ws=$WS_LINE"
if echo "$WS_LINE" | grep -q 'only_show_image:=False'; then
  echo "KEYPOINTS_OVERLAY_ENABLED"
elif echo "$WS_LINE" | grep -q 'only_show_image:=True'; then
  echo "KEYPOINTS_OVERLAY_DISABLED_FAIL"
  exit 1
else
  # launch may have already expanded; check log / port
  if ss -ltn | grep -q ':8000'; then
    echo "WEBSOCKET_PORT_8000_UP (cmdline args may be collapsed)"
  else
    echo "WEBSOCKET_MISSING"
    exit 1
  fi
fi

echo "=== mouth status (hold/thresh) ==="
curl -s --max-time 2 http://127.0.0.1:8011/status || true
echo
echo "=== landmarks topic sample ==="
timeout 8 ros2 topic echo /hobot_face_landmarks_detection --once 2>&1 | head -40 || true
echo "=== orbbec after ==="
pgrep -af 'orbbec|component_container|Gemini' | head -10 || true
echo "==== $(date -Iseconds) deploy_speed_keypoints DONE ===="
