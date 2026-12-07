#!/usr/bin/env bash
# Install OFFER_TO_FACE (bottle ~10 cm in front of face after grasp); restart cup + face.
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_face_offer BEGIN ===="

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
install_lf /tmp/_deploy_cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
install_lf /tmp/_deploy_cup_stereo_distance.py "$AIR/scripts/cup_stereo_distance.py" || true
install_lf /tmp/_deploy_start_cup_seek.sh /home/sunrise/start_cup_seek.sh
chmod +x /home/sunrise/start_cup_seek.sh

python3 -m py_compile /home/sunrise/airbot/grasp_sequence.py && echo GS_OK
python3 - <<'PY'
import ast
ast.parse(open("/home/sunrise/cup_stereo_distance.py", encoding="utf-8").read())
print("CUP_AST_OK")
PY

grep -q 'OFFER_TO_FACE' /home/sunrise/airbot/grasp_sequence.py
grep -q 'AIRBOT_FACE_OFFER_DIST_M' /home/sunrise/airbot/grasp_sequence.py
grep -q 'AIRBOT_FACE_OFFER_DIST_M' /home/sunrise/start_cup_seek.sh
grep -q '_sample_face_cam_xyz' /home/sunrise/cup_stereo_distance.py
grep -q 'offre visage' /home/sunrise/cup_stereo_distance.py
grep -q 'AIRBOT_GRASP_PUSH_M=.*0\.35' /home/sunrise/start_cup_seek.sh
echo "LOCAL_MARKERS_OK"

python3 - <<'PY'
from airbot.grasp_sequence import GraspSequence
class _A: pass
gs = GraspSequence.__new__(GraspSequence)
import os
for k in list(os.environ):
    if k.startswith("AIRBOT_GRASP_") or k.startswith("AIRBOT_FACE_OFFER"):
        os.environ.pop(k, None)
GraspSequence.__init__(gs, _A())
assert abs(gs.push_m - 0.35) < 1e-9, gs.push_m
assert abs(gs.face_offer_dist_m - 0.10) < 1e-9, gs.face_offer_dist_m
assert gs.face_offer is True
d, tgt, r, err = gs._offer_delta_cam([0.0, 0.0, 0.80])
# Face at 80 cm → offer point at 70 cm along ray; distance_err = |r−0.10|=70 cm.
assert abs(tgt[2] - 0.70) < 1e-4, tgt
assert abs(err - 0.70) < 1e-4, err
assert abs(r - 0.80) < 1e-9, r
print("OFFER_MATH_OK target_z=", round(tgt[2], 4), "distance_err=", round(err, 4), "push=", gs.push_m)
PY

# Stop cup seek — keep manual UI if any
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/airbot_estop.flag /tmp/face_bpu_pause.flag
: >/tmp/cup_stereo_distance.log

unset AIRBOT_GRASP_PUSH_M AIRBOT_GRASP_RETREAT_M AIRBOT_FACE_OFFER_DIST_M || true
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_GRASP_PUSH_M=0.35
export AIRBOT_GRASP_RETREAT_M=0.35
export AIRBOT_FACE_OFFER=1
export AIRBOT_FACE_OFFER_DIST_M=0.10
bash /home/sunrise/start_cup_seek.sh
sleep 4
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "cup_pid=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_PUSH_M|AIRBOT_FACE_OFFER|AIRBOT_GRASP_RETREAT_M' | sort

# Resume face path (needed for offer after grasp CLOSE)
if [[ -x /home/sunrise/resume_face_bpu.sh ]]; then
  nohup bash /home/sunrise/resume_face_bpu.sh >/tmp/resume_face_on_offer_deploy.log 2>&1 &
  echo "face_resume_requested"
fi

python3 - <<'PY'
import os
d={}
pid=open("/tmp/cup_stereo_distance.pid").read().strip()
raw=open(f"/proc/{pid}/environ","rb").read().split(b"\0")
for x in raw:
  if b"=" in x:
    k,v=x.split(b"=",1); d[k.decode()]=v.decode()
push=float(d["AIRBOT_GRASP_PUSH_M"])
offer=float(d.get("AIRBOT_FACE_OFFER_DIST_M","0"))
assert abs(push-0.35)<1e-6, push
assert abs(offer-0.10)<1e-6, offer
assert d.get("AIRBOT_FACE_OFFER","1") in ("1","true","yes","on")
print(f"PROOF_ENV PUSH={push} OFFER_DIST={offer} FACE_OFFER={d.get('AIRBOT_FACE_OFFER')} OK")
print(f"PID={pid}")
PY

pgrep -af 'cup_stereo_distance' || true
pgrep -af 'mono2d_body_detection|face_landmarks_detection' | head -5 || true
echo "==== $(date -Iseconds) deploy_face_offer DONE ===="
