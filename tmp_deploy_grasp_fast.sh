#!/usr/bin/env bash
# Aggressive CENTER→PRISE: wider Z/center, confirm=0, FOV log-only, good-enough 1.5s.
# Keep PUSH 0.70 m. Restart cup seek only (mouth untouched).
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_grasp_fast BEGIN ===="

install_lf() {
  local src="$1" dst="$2"
  [ -f "$src" ] || { echo "MISSING $src"; return 1; }
  mkdir -p "$(dirname "$dst")"
  tr -d '\r' <"$src" >"${dst}.lf"
  mv "${dst}.lf" "$dst"
  echo "installed $dst"
}

install_lf /tmp/_deploy_cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
install_lf /tmp/_deploy_visual_servo.py /home/sunrise/airbot/visual_servo.py
install_lf /tmp/_deploy_visual_servo.py "$AIR/scripts/airbot/visual_servo.py" || true
install_lf /tmp/_deploy_grasp_sequence.py /home/sunrise/airbot/grasp_sequence.py
install_lf /tmp/_deploy_grasp_sequence.py "$AIR/scripts/airbot/grasp_sequence.py" || true
install_lf /tmp/_deploy_start_cup_seek.sh /home/sunrise/start_cup_seek.sh
chmod +x /home/sunrise/start_cup_seek.sh

python3 -m py_compile /home/sunrise/cup_stereo_distance.py && echo CUP_OK
python3 -m py_compile /home/sunrise/airbot/visual_servo.py && echo VS_OK
python3 -m py_compile /home/sunrise/airbot/grasp_sequence.py && echo GS_OK

# Marker checks
grep -q 'AIRBOT_GRASP_Z_TOL_M=.*0\.14' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_CENTER_FRAC_TOL=.*0\.18' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_CENTER_PX_TOL=.*80' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_CENTER_CONFIRM_N=.*0' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_CONFIRM_N=.*0' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_CENTER_GOOD_ENOUGH_S' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_PUSH_M=.*0\.70' /home/sunrise/start_cup_seek.sh
grep -q 'CENTER_GOOD_ENOUGH' /home/sunrise/cup_stereo_distance.py
grep -q 'FOV_GATE_LOG_ONLY' /home/sunrise/airbot/visual_servo.py
grep -q 'No settle after open' /home/sunrise/airbot/grasp_sequence.py
echo "LOCAL_MARKERS_OK"

python3 - <<'PY'
import os
for k in (
    "AIRBOT_GRASP_Z_TOL_M","AIRBOT_CENTER_FRAC_TOL","AIRBOT_CENTER_PX_TOL",
    "AIRBOT_CENTER_CONFIRM_N","AIRBOT_GRASP_CONFIRM_N","AIRBOT_GRASP_PUSH_M",
):
    os.environ.pop(k, None)
from airbot.visual_servo import EyeInHandServo
from airbot.grasp_sequence import GraspSequence
class _A: pass
vs = EyeInHandServo.__new__(EyeInHandServo)
EyeInHandServo.__init__(vs, _A())
assert abs(vs.z_tol - 0.14) < 1e-9, vs.z_tol
assert abs(vs.center_frac_tol - 0.18) < 1e-9, vs.center_frac_tol
assert abs(vs.center_px_tol - 80.0) < 1e-9, vs.center_px_tol
assert vs.ready_confirm_n == 0, vs.ready_confirm_n
assert vs.center_confirm_n == 0, vs.center_confirm_n
print("VS_DEFAULTS_OK", vs.z_tol, vs.center_frac_tol, vs.center_px_tol,
      vs.ready_confirm_n, vs.center_confirm_n)
gs = GraspSequence.__new__(GraspSequence)
GraspSequence.__init__(gs, _A())
assert abs(gs.push_m - 0.70) < 1e-9, gs.push_m
print("PUSH_UNCHANGED_OK", gs.push_m)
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

# Clear sticky overrides so start script defaults win (keep push 0.70).
unset AIRBOT_GRASP_Z_TOL_M AIRBOT_CENTER_FRAC_TOL AIRBOT_CENTER_PX_TOL \
  AIRBOT_CENTER_CONFIRM_N AIRBOT_GRASP_CONFIRM_N AIRBOT_CENTER_GOOD_ENOUGH_S || true
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_GRASP_PUSH_M=0.70
export AIRBOT_GRASP_RETREAT_M=0.70
export AIRBOT_GRASP_PUSH_MAX_M=0.95
export AIRBOT_GRASP_Z_TOL_M=0.14
export AIRBOT_CENTER_FRAC_TOL=0.18
export AIRBOT_CENTER_PX_TOL=80
export AIRBOT_CENTER_CONFIRM_N=0
export AIRBOT_GRASP_CONFIRM_N=0
export AIRBOT_CENTER_GOOD_ENOUGH_S=1.5
bash /home/sunrise/start_cup_seek.sh
sleep 4
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "cup_pid=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_Z_TOL|AIRBOT_CENTER_|AIRBOT_GRASP_CONFIRM|AIRBOT_GRASP_PUSH|AIRBOT_APPROACH_GATE' | sort

python3 - <<'PY'
pid=open("/tmp/cup_stereo_distance.pid").read().strip()
raw=open(f"/proc/{pid}/environ","rb").read().split(b"\0")
d={}
for x in raw:
  if b"=" in x:
    k,v=x.split(b"=",1); d[k.decode()]=v.decode()
checks={
  "AIRBOT_GRASP_Z_TOL_M":"0.14",
  "AIRBOT_CENTER_FRAC_TOL":"0.18",
  "AIRBOT_CENTER_PX_TOL":"80",
  "AIRBOT_CENTER_CONFIRM_N":"0",
  "AIRBOT_GRASP_CONFIRM_N":"0",
  "AIRBOT_CENTER_GOOD_ENOUGH_S":"1.5",
  "AIRBOT_GRASP_PUSH_M":"0.70",
}
for k,exp in checks.items():
  got=d.get(k)
  assert got==exp, (k,got,exp)
print(f"PROOF_ENV OK PID={pid}")
for k,exp in checks.items():
  print(f"  {k}={exp}")
PY

grep -E 'cup_stereo_distance ready|YOLO|AIRBOT ready|ERROR|Traceback' /tmp/cup_stereo_distance.log | tail -20
pgrep -af 'cup_stereo_distance|mouth_open_alert' || true
echo "==== $(date -Iseconds) deploy_grasp_fast DONE ===="
