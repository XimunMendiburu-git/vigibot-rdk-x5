#!/usr/bin/env bash
# Restore workable stereo Z/height gates after overly tight deploy.
# Keep PUSH 0.35 m and face offer 10 cm. Restart cup seek only.
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_loosen_grasp_gates BEGIN ===="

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

grep -q 'AIRBOT_GRASP_Z_TOL_M=.*0\.08' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_HEIGHT_TOL_M=.*0\.10' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_V_TOL=.*0\.18' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_CENTER_GOOD_ENOUGH_S=.*2\.5' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_PUSH_M=.*0\.35' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_FACE_OFFER_DIST_M=.*0\.10' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_HEIGHT_TOL_M", 0.10)' /home/sunrise/cup_stereo_distance.py
grep -q 'AIRBOT_GRASP_Z_TOL_M", 0.08)' /home/sunrise/airbot/visual_servo.py
echo "LOCAL_MARKERS_OK"

# Stop cup seek — keep face/mouth if possible
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/airbot_estop.flag
: >/tmp/cup_stereo_distance.log

# Clear sticky tight overrides from previous deploy.
unset AIRBOT_GRASP_Z_TOL_M AIRBOT_GRASP_CONFIRM_N AIRBOT_CENTER_GOOD_ENOUGH_S \
  AIRBOT_GRASP_HEIGHT_TOL_M AIRBOT_GRASP_V_TOL AIRBOT_GRASP_PUSH_M \
  AIRBOT_GRASP_RETREAT_M AIRBOT_FACE_OFFER_DIST_M AIRBOT_FACE_OFFER || true
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_GRASP_PUSH_M=0.35
export AIRBOT_GRASP_RETREAT_M=0.35
export AIRBOT_GRASP_PUSH_MAX_M=0.60
export AIRBOT_GRASP_Z_TOL_M=0.08
export AIRBOT_GRASP_HEIGHT_TOL_M=0.10
export AIRBOT_GRASP_V_TOL=0.18
export AIRBOT_GRASP_CONFIRM_N=2
export AIRBOT_CENTER_GOOD_ENOUGH_S=2.5
export AIRBOT_FACE_OFFER=1
export AIRBOT_FACE_OFFER_DIST_M=0.10
bash /home/sunrise/start_cup_seek.sh
sleep 4
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "cup_pid=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_Z|AIRBOT_GRASP_CONFIRM|AIRBOT_CENTER_GOOD|AIRBOT_GRASP_HEIGHT|AIRBOT_GRASP_V_TOL|AIRBOT_GRASP_PUSH|AIRBOT_FACE_OFFER' | sort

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
  "AIRBOT_GRASP_Z_TOL_M":"0.08",
  "AIRBOT_GRASP_CONFIRM_N":"2",
  "AIRBOT_CENTER_GOOD_ENOUGH_S":"2.5",
  "AIRBOT_GRASP_HEIGHT_TOL_M":"0.10",
  "AIRBOT_GRASP_V_TOL":"0.18",
  "AIRBOT_GRASP_PUSH_M":"0.35",
  "AIRBOT_FACE_OFFER_DIST_M":"0.10",
}
for k,v in want.items():
    got=d.get(k)
    assert got==v, (k,got,v)
    print(f"ENV_OK {k}={got}")
print(f"PROOF_PID={pid}")
PY

# Wait briefly for ready line
sleep 2
grep -E 'cup_stereo_distance ready|grasp_z=' /tmp/cup_stereo_distance.log | tail -3
pgrep -af 'cup_stereo_distance' || true
echo "==== $(date -Iseconds) deploy_loosen_grasp_gates END ===="
