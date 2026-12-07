#!/usr/bin/env bash
# Tighten stereo Z/height grasp gates; disable CENTER_GOOD_ENOUGH force.
# Keep PUSH 0.30 m. Restart cup seek only.
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_stereo_z_gate BEGIN ===="

install_lf() {
  local src="$1" dst="$2"
  [ -f "$src" ] || { echo "MISSING $src"; return 1; }
  mkdir -p "$(dirname "$dst")"
  tr -d '\r' <"$src" >"${dst}.lf"
  mv "${dst}.lf" "$dst"
  echo "installed $dst"
}

install_lf /tmp/_deploy_cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
install_lf /tmp/_deploy_cup_stereo_distance.py "$AIR/scripts/cup_stereo_distance.py" || true
install_lf /tmp/_deploy_visual_servo.py /home/sunrise/airbot/visual_servo.py
install_lf /tmp/_deploy_visual_servo.py "$AIR/scripts/airbot/visual_servo.py" || true
install_lf /tmp/_deploy_start_cup_seek.sh /home/sunrise/start_cup_seek.sh
chmod +x /home/sunrise/start_cup_seek.sh

python3 -m py_compile /home/sunrise/cup_stereo_distance.py && echo CUP_OK
python3 -m py_compile /home/sunrise/airbot/visual_servo.py && echo VS_OK

grep -q 'AIRBOT_GRASP_Z_TOL_M=.*0\.05' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_CONFIRM_N=.*2' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_CENTER_GOOD_ENOUGH_S=.*0' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_HEIGHT_TOL_M' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_V_TOL' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_PUSH_M=.*0\.30' /home/sunrise/start_cup_seek.sh
grep -q '_stereo_grasp_gate' /home/sunrise/cup_stereo_distance.py
grep -q 'GRASP_BLOCKED' /home/sunrise/cup_stereo_distance.py
grep -q 'GRASP_ALLOWED' /home/sunrise/cup_stereo_distance.py
grep -q 'CENTER→re-APPROACH' /home/sunrise/cup_stereo_distance.py
grep -q 'AIRBOT_GRASP_Z_TOL_M", 0.05)' /home/sunrise/airbot/visual_servo.py
grep -q 'AIRBOT_GRASP_CONFIRM_N", 2)' /home/sunrise/airbot/visual_servo.py
echo "LOCAL_MARKERS_OK"

python3 - <<'PY'
import os
for k in (
    "AIRBOT_GRASP_Z_TOL_M","AIRBOT_GRASP_CONFIRM_N","AIRBOT_CENTER_GOOD_ENOUGH_S",
    "AIRBOT_GRASP_HEIGHT_TOL_M","AIRBOT_GRASP_V_TOL","AIRBOT_GRASP_PUSH_M",
):
    os.environ.pop(k, None)
from airbot.visual_servo import EyeInHandServo
class _A: pass
vs = EyeInHandServo.__new__(EyeInHandServo)
EyeInHandServo.__init__(vs, _A())
assert abs(vs.z_tol - 0.05) < 1e-9, vs.z_tol
assert vs.ready_confirm_n == 2, vs.ready_confirm_n
assert abs(vs.z_target - 0.25) < 1e-9, vs.z_target
print("VS_DEFAULTS_OK", "z_tol", vs.z_tol, "confirm", vs.ready_confirm_n, "z_target", vs.z_target)
PY

# Stop cup seek — keep :8014 / mouth
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/airbot_estop.flag
: >/tmp/cup_stereo_distance.log

# Clear sticky overrides so start-script defaults win (keep push 0.30).
unset AIRBOT_GRASP_Z_TOL_M AIRBOT_GRASP_CONFIRM_N AIRBOT_CENTER_GOOD_ENOUGH_S \
  AIRBOT_GRASP_HEIGHT_TOL_M AIRBOT_GRASP_V_TOL || true
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_GRASP_PUSH_M=0.30
export AIRBOT_GRASP_RETREAT_M=0.30
export AIRBOT_GRASP_PUSH_MAX_M=0.55
export AIRBOT_GRASP_Z_TOL_M=0.05
export AIRBOT_GRASP_CONFIRM_N=2
export AIRBOT_CENTER_GOOD_ENOUGH_S=0
export AIRBOT_GRASP_HEIGHT_TOL_M=0.04
export AIRBOT_GRASP_V_TOL=0.12
bash /home/sunrise/start_cup_seek.sh
sleep 4
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "cup_pid=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_Z|AIRBOT_GRASP_CONFIRM|AIRBOT_CENTER_GOOD|AIRBOT_GRASP_HEIGHT|AIRBOT_GRASP_V_TOL|AIRBOT_GRASP_PUSH' | sort

python3 - <<'PY'
pid=open("/tmp/cup_stereo_distance.pid").read().strip()
raw=open(f"/proc/{pid}/environ","rb").read().split(b"\0")
d={}
for x in raw:
    if b"=" in x:
        k,v=x.split(b"=",1)
        d[k.decode()]=v.decode()
want={
  "AIRBOT_GRASP_Z_M":"0.25",
  "AIRBOT_GRASP_Z_TOL_M":"0.05",
  "AIRBOT_GRASP_CONFIRM_N":"2",
  "AIRBOT_CENTER_GOOD_ENOUGH_S":"0",
  "AIRBOT_GRASP_HEIGHT_TOL_M":"0.04",
  "AIRBOT_GRASP_V_TOL":"0.12",
  "AIRBOT_GRASP_PUSH_M":"0.30",
}
for k,v in want.items():
    got=d.get(k)
    assert got==v, (k,got,v)
    print(f"ENV_OK {k}={got}")
print(f"PROOF_PID={pid}")
PY

echo "==== $(date -Iseconds) deploy_stereo_z_gate END ===="
