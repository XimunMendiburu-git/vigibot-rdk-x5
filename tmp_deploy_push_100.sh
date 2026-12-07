#!/usr/bin/env bash
# Install push_base 1.00 m franco + speed/reliability fixes; restart cup (+ mouth).
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_push_100 BEGIN ===="

install_lf() {
  local src="$1" dst="$2"
  [ -f "$src" ] || { echo "MISSING $src"; return 1; }
  mkdir -p "$(dirname "$dst")"
  tr -d '\r' <"$src" >"${dst}.lf"
  mv "${dst}.lf" "$dst"
  echo "installed $dst"
}

install_lf /tmp/_deploy_grasp_sequence.py /home/sunrise/airbot/grasp_sequence.py
install_lf /tmp/_deploy_grasp_sequence.py "$AIR/scripts/airbot/grasp_sequence.py" || true
install_lf /tmp/_deploy_driver.py /home/sunrise/airbot/driver.py
install_lf /tmp/_deploy_driver.py "$AIR/scripts/airbot/driver.py" || true
install_lf /tmp/_deploy_visual_servo.py /home/sunrise/airbot/visual_servo.py
install_lf /tmp/_deploy_visual_servo.py "$AIR/scripts/airbot/visual_servo.py" || true
install_lf /tmp/_deploy_cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
install_lf /tmp/_deploy_start_cup_seek.sh /home/sunrise/start_cup_seek.sh
chmod +x /home/sunrise/start_cup_seek.sh

python3 -m py_compile /home/sunrise/airbot/grasp_sequence.py && echo GS_OK
python3 -m py_compile /home/sunrise/airbot/driver.py && echo DRV_OK
python3 -m py_compile /home/sunrise/airbot/visual_servo.py && echo SERVO_OK
python3 -m py_compile /home/sunrise/cup_stereo_distance.py && echo CUP_OK

grep -q 'AIRBOT_GRASP_PUSH_M=.*1\.00' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_RETREAT_M=.*1\.00' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_PUSH_MAX_M=.*1\.25' /home/sunrise/start_cup_seek.sh
grep -q '1\.00' /home/sunrise/airbot/grasp_sequence.py
grep -q '1\.25' /home/sunrise/airbot/grasp_sequence.py
grep -q 'cmd_vs_exec\|ADVANCE cmd' /home/sunrise/airbot/grasp_sequence.py
grep -q 'no FOV abort\|push continues' /home/sunrise/cup_stereo_distance.py
grep -q '0\.70, 0\.70, 0\.70' /home/sunrise/cup_stereo_distance.py
echo "LOCAL_MARKERS_OK"

python3 - <<'PY'
from airbot.grasp_sequence import GraspSequence
class _A: pass
gs = GraspSequence.__new__(GraspSequence)
import os
for k in ("AIRBOT_GRASP_PUSH_M","AIRBOT_GRASP_RETREAT_M","AIRBOT_GRASP_PUSH_MAX_M","AIRBOT_GRASP_Z_M"):
    os.environ.pop(k, None)
GraspSequence.__init__(gs, _A())
assert abs(gs.push_m - 1.00) < 1e-9, gs.push_m
assert abs(gs.retreat_m - 1.00) < 1e-9, gs.retreat_m
assert abs(gs.push_max_m - 1.25) < 1e-9, gs.push_max_m
assert gs.push_max_m >= 1.20
p25 = gs.adaptive_push_m(0.25)
p30 = gs.adaptive_push_m(0.30)
p50 = gs.adaptive_push_m(0.50)
assert abs(p25 - 1.00) < 1e-6, p25
assert abs(p30 - 1.05) < 1e-6, p30
assert p50 <= 1.25 + 1e-9
assert p25 < gs.push_max_m - 0.01, "base must not sit on MAX clamp"
print("ADAPTIVE_OK push@0.25=", p25, "push@0.30=", p30, "push@0.50=", p50, "max=", gs.push_max_m)
print("NO_CLAMP_AT_BASE ok")
PY

# Stop cup seek — keep :8014
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/airbot_estop.flag
: >/tmp/cup_stereo_distance.log

# Clear sticky shell overrides so defaults from start script win.
unset AIRBOT_GRASP_PUSH_M AIRBOT_GRASP_RETREAT_M AIRBOT_GRASP_PUSH_MAX_M || true
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_GRASP_PUSH_M=1.00
export AIRBOT_GRASP_RETREAT_M=1.00
export AIRBOT_GRASP_PUSH_MAX_M=1.25
export AIRBOT_GRASP_SETTLE_S=0.12
export AIRBOT_GRASP_STEP_PAUSE_S=0.005
export AIRBOT_GRASP_CHUNK_M=0.028
export AIRBOT_HOME_MAX_VEL=0.70
export AIRBOT_SERVO_MAX_STEP_M=0.014
export AIRBOT_CART_MAX_STEP_M=0.016
bash /home/sunrise/start_cup_seek.sh
sleep 4
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "cup_pid=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_PUSH_M|AIRBOT_GRASP_RETREAT_M|AIRBOT_GRASP_PUSH_MAX_M|AIRBOT_GRASP_Z_M|AIRBOT_HOME_MAX_VEL|AIRBOT_SERVO_MAX_STEP|AIRBOT_CART_MAX_STEP|AIRBOT_GRASP_SETTLE|AIRBOT_GRASP_STEP|AIRBOT_GRASP_CHUNK' | sort

# Proof: adaptive at base is 1.00 and MAX leaves headroom
python3 - <<'PY'
import os
d={}
pid=open("/tmp/cup_stereo_distance.pid").read().strip()
raw=open(f"/proc/{pid}/environ","rb").read().split(b"\0")
for x in raw:
  if b"=" in x:
    k,v=x.split(b"=",1); d[k.decode()]=v.decode()
push=float(d["AIRBOT_GRASP_PUSH_M"])
retreat=float(d["AIRBOT_GRASP_RETREAT_M"])
mx=float(d["AIRBOT_GRASP_PUSH_MAX_M"])
assert abs(push-1.00)<1e-6 and abs(retreat-1.00)<1e-6, (push,retreat)
assert mx>=1.20, mx
assert push < mx - 0.05, "PUSH would clamp against MAX"
print(f"PROOF_ENV PUSH={push} RETREAT={retreat} MAX={mx} headroom={mx-push:.2f}m OK")
PY

# Restart mouth if needed (stuck handoff after cup death)
set +u
source /opt/ros/humble/setup.bash 2>/dev/null || true
source /opt/tros/humble/setup.bash 2>/dev/null || true
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export RMW_IMPLEMENTATION="${RMW_IMPLEMENTATION:-rmw_fastrtps_cpp}"
pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
sleep 1
: >/tmp/mouth_open_alert.log
nohup env PYTHONUNBUFFERED=1 python3 -u /home/sunrise/mouth_open_alert.py >>/tmp/mouth_open_alert.log 2>&1 &
echo $! >/tmp/mouth_open_alert.pid
echo "mouth_pid=$(cat /tmp/mouth_open_alert.pid)"
sleep 2
pgrep -af 'cup_stereo_distance|mouth_open_alert' || true
echo "==== $(date -Iseconds) deploy_push_100 DONE ===="
