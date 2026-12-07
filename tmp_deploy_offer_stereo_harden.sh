#!/usr/bin/env bash
# Harden post-grasp OFFER: unload YOLO, resume face+stereo, UI détection→offre.
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_offer_stereo_harden BEGIN ===="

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
# Keep resume_face helper in sync if shipped.
if [[ -f /tmp/_deploy_resume_face_bpu.sh ]]; then
  install_lf /tmp/_deploy_resume_face_bpu.sh /home/sunrise/resume_face_bpu.sh
  chmod +x /home/sunrise/resume_face_bpu.sh
fi

python3 -m py_compile /home/sunrise/airbot/grasp_sequence.py && echo GS_OK
python3 - <<'PY'
import ast
ast.parse(open("/home/sunrise/cup_stereo_distance.py", encoding="utf-8").read())
print("CUP_AST_OK")
PY

grep -q 'FACE_DETECT' /home/sunrise/airbot/grasp_sequence.py
grep -q 'stereo_z=' /home/sunrise/airbot/grasp_sequence.py
grep -q 'détection visage' /home/sunrise/cup_stereo_distance.py
grep -q 'offre {offer_cm' /home/sunrise/cup_stereo_distance.py || grep -q 'offre ' /home/sunrise/cup_stereo_distance.py
grep -q '_face_offer_active' /home/sunrise/cup_stereo_distance.py
grep -q 'NEVER reload YOLO' /home/sunrise/cup_stereo_distance.py
grep -q 'YOLO unloaded + gc' /home/sunrise/cup_stereo_distance.py
grep -q 'AIRBOT_GRASP_PUSH_M=.*0\.35' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_FACE_OFFER_DIST_M=.*0\.10' /home/sunrise/start_cup_seek.sh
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
d, tgt, r, err = gs._offer_delta_cam([0.05, -0.02, 0.80])
# Face at ~80.3 cm → offer point scaled by (r-0.10)/r
assert abs(err - (r - 0.10)) < 1e-6, (err, r)
print("OFFER_MATH_OK r=", round(r, 4), "tgt_z=", round(tgt[2], 4), "push=", gs.push_m)
PY

# Restart cup (+ clear pause); resume face for offer readiness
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
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_PUSH_M|AIRBOT_FACE_OFFER|AIRBOT_GRASP_RETREAT_M|MOUTH_HOLD' | sort || true

if [[ -x /home/sunrise/resume_face_bpu.sh ]]; then
  nohup bash /home/sunrise/resume_face_bpu.sh >/tmp/resume_face_on_offer_deploy.log 2>&1 &
  echo "face_resume_requested"
fi
sleep 3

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

echo "---- code path markers ----"
grep -n 'FACE_DETECT\|OFFER_TO_FACE\|détection visage\|_resume_face_for_offer\|NEVER reload YOLO' \
  /home/sunrise/airbot/grasp_sequence.py /home/sunrise/cup_stereo_distance.py | head -40

echo "---- recent cup log (offer-related) ----"
grep -E 'OFFER_TO_FACE|FACE_DETECT|face offer|offre|détection visage|YOLO unloaded' \
  /tmp/cup_stereo_distance.log | tail -30 || true

echo "---- face / mouth hold ----"
pgrep -af 'cup_stereo_distance' || true
pgrep -af 'mono2d_body_detection|face_landmarks_detection' | head -8 || true
if [[ -f /tmp/mouth_open_alert.pid ]]; then
  MPID=$(cat /tmp/mouth_open_alert.pid)
  tr '\0' '\n' < /proc/$MPID/environ 2>/dev/null | grep MOUTH_HOLD_S || echo "mouth_hold_env=? (pid $MPID)"
fi
grep -E 'MOUTH_HOLD_S' /home/sunrise/start_mouth_open_alert.sh /home/sunrise/start_face_landmarks_gemini.sh 2>/dev/null | head -5 || true

echo "==== $(date -Iseconds) deploy_offer_stereo_harden DONE ===="
