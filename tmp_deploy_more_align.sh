#!/usr/bin/env bash
# More alignment iterations before grasp (far starts + confirm_n + good_enough gate).
# Keep PUSH 0.35 m and face offer untouched. Restart cup seek only.
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_more_align BEGIN ===="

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

grep -q 'AIRBOT_GRASP_CONFIRM_N=.*4' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_CENTER_CONFIRM_N=.*4' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_CENTER_GOOD_ENOUGH_S=.*8' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_CENTER_GOOD_ENOUGH_MAX_FRAC' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_APPROACH_TIMEOUT_S=.*150' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_CENTER_TIMEOUT_S=.*150' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_APPROACH_FAR_EXTRA_CONFIRM' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_PUSH_M=.*0\.35' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_FACE_OFFER_DIST_M=.*0\.10' /home/sunrise/start_cup_seek.sh
grep -q 'CENTER_GOOD_ENOUGH deferred' /home/sunrise/cup_stereo_distance.py
grep -q 'approach_far_extra_confirm' /home/sunrise/airbot/visual_servo.py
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

# Clear sticky aggressive overrides from previous deploys.
unset AIRBOT_GRASP_CONFIRM_N AIRBOT_CENTER_CONFIRM_N AIRBOT_CENTER_GOOD_ENOUGH_S \
  AIRBOT_CENTER_GOOD_ENOUGH_MAX_FRAC AIRBOT_APPROACH_TIMEOUT_S AIRBOT_CENTER_TIMEOUT_S \
  AIRBOT_APPROACH_FAR_Z_EXTRA_M AIRBOT_APPROACH_FAR_STEP_SCALE \
  AIRBOT_APPROACH_FAR_EXTRA_CONFIRM AIRBOT_GRASP_PUSH_M AIRBOT_GRASP_RETREAT_M \
  AIRBOT_FACE_OFFER_DIST_M AIRBOT_FACE_OFFER || true
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_GRASP_PUSH_M=0.35
export AIRBOT_GRASP_RETREAT_M=0.35
export AIRBOT_GRASP_PUSH_MAX_M=0.60
export AIRBOT_GRASP_CONFIRM_N=4
export AIRBOT_CENTER_CONFIRM_N=4
export AIRBOT_CENTER_GOOD_ENOUGH_S=8
export AIRBOT_CENTER_GOOD_ENOUGH_MAX_FRAC=0.28
export AIRBOT_APPROACH_TIMEOUT_S=150
export AIRBOT_CENTER_TIMEOUT_S=150
export AIRBOT_APPROACH_FAR_Z_EXTRA_M=0.20
export AIRBOT_APPROACH_FAR_STEP_SCALE=0.75
export AIRBOT_APPROACH_FAR_EXTRA_CONFIRM=2
export AIRBOT_FACE_OFFER=1
export AIRBOT_FACE_OFFER_DIST_M=0.10
bash /home/sunrise/start_cup_seek.sh
sleep 4
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "cup_pid=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_CONFIRM|AIRBOT_CENTER_CONFIRM|AIRBOT_CENTER_GOOD|AIRBOT_APPROACH_TIMEOUT|AIRBOT_CENTER_TIMEOUT|AIRBOT_APPROACH_FAR|AIRBOT_GRASP_PUSH|AIRBOT_FACE_OFFER' | sort

python3 - <<'PY'
pid=open("/tmp/cup_stereo_distance.pid").read().strip()
raw=open(f"/proc/{pid}/environ","rb").read().split(b"\0")
d={}
for x in raw:
    if b"=" in x:
        k,v=x.split(b"=",1)
        d[k.decode()]=v.decode()
want={
  "AIRBOT_GRASP_CONFIRM_N":"4",
  "AIRBOT_CENTER_CONFIRM_N":"4",
  "AIRBOT_CENTER_GOOD_ENOUGH_S":"8",
  "AIRBOT_CENTER_GOOD_ENOUGH_MAX_FRAC":"0.28",
  "AIRBOT_APPROACH_TIMEOUT_S":"150",
  "AIRBOT_CENTER_TIMEOUT_S":"150",
  "AIRBOT_APPROACH_FAR_EXTRA_CONFIRM":"2",
  "AIRBOT_APPROACH_FAR_STEP_SCALE":"0.75",
  "AIRBOT_GRASP_PUSH_M":"0.35",
  "AIRBOT_FACE_OFFER_DIST_M":"0.10",
}
for k,v in want.items():
    got=d.get(k)
    assert got==v, (k,got,v)
    print(f"ENV_OK {k}={got}")
print(f"PROOF_PID={pid}")
PY

sleep 2
grep -E 'cup_stereo_distance ready|good_enough=|center_timeout=|grasp_z=' /tmp/cup_stereo_distance.log | tail -5
pgrep -af 'cup_stereo_distance' || true
echo "==== $(date -Iseconds) deploy_more_align END ===="
