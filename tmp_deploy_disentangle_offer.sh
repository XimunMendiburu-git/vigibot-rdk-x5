#!/usr/bin/env bash
# Disentangle mouth trigger vs post-grasp offer_face; restart mouth+cup.
set -euo pipefail
export HOME=/home/sunrise

echo "==== $(date -Iseconds) deploy_disentangle_offer BEGIN ===="

install_lf() {
  local src="$1" dst="$2"
  [ -f "$src" ] || { echo "MISSING $src"; return 1; }
  mkdir -p "$(dirname "$dst")"
  tr -d '\r' <"$src" >"${dst}.lf"
  mv "${dst}.lf" "$dst"
  echo "installed $dst"
}

install_lf /tmp/_deploy_mouth_open_alert.py /home/sunrise/mouth_open_alert.py
install_lf /tmp/_deploy_cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
install_lf /tmp/_deploy_grasp_sequence.py /home/sunrise/airbot/grasp_sequence.py
# Keep repo mirror in sync if present
AIR=/home/sunrise/vigibot-airbot
install_lf /tmp/_deploy_mouth_open_alert.py "$AIR/scripts/mouth_open_alert.py" || true
install_lf /tmp/_deploy_cup_stereo_distance.py "$AIR/scripts/cup_stereo_distance.py" || true
install_lf /tmp/_deploy_grasp_sequence.py "$AIR/scripts/airbot/grasp_sequence.py" || true
if [[ -f /tmp/_deploy_start_mouth_open_alert.sh ]]; then
  install_lf /tmp/_deploy_start_mouth_open_alert.sh /home/sunrise/start_mouth_open_alert.sh
  chmod +x /home/sunrise/start_mouth_open_alert.sh
fi
if [[ -f /tmp/_deploy_start_cup_seek.sh ]]; then
  install_lf /tmp/_deploy_start_cup_seek.sh /home/sunrise/start_cup_seek.sh
  chmod +x /home/sunrise/start_cup_seek.sh
fi

python3 - <<'PY'
import ast
for p in (
    "/home/sunrise/mouth_open_alert.py",
    "/home/sunrise/cup_stereo_distance.py",
    "/home/sunrise/airbot/grasp_sequence.py",
):
    ast.parse(open(p, encoding="utf-8").read())
    print("AST_OK", p)
PY

# Markers: mouth trigger intact; offer_face distinct
grep -q 'MOUTH_HOLD_S.*, 0.0)' /home/sunrise/mouth_open_alert.py || grep -q 'hold_s = _env_float("MOUTH_HOLD_S", 0.0)' /home/sunrise/mouth_open_alert.py
grep -q 'MOUTH_OPEN_THRESH", 0.22)' /home/sunrise/mouth_open_alert.py
grep -q 'PHASE_OFFER_FACE = "offer_face"' /home/sunrise/cup_stereo_distance.py
grep -q 'MSG_IDLE_MOUTH = "attente bouche"' /home/sunrise/cup_stereo_distance.py
grep -q 'MSG_OFFER_FACE = "offre visage (stéréo)"' /home/sunrise/cup_stereo_distance.py
grep -q 'offer_face' /home/sunrise/mouth_open_alert.py
grep -q 'mouth-open NOT required' /home/sunrise/airbot/grasp_sequence.py
echo "LOCAL_MARKERS_OK"

# Restart cup
if [[ -f /tmp/cup_stereo_distance.pid ]]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/airbot_estop.flag
# Keep face_bpu_pause cleared for idle mouth; cup will pause again on seek
rm -f /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/mouth_handoff.flag 2>/dev/null || true
: >/tmp/cup_stereo_distance.log

unset AIRBOT_GRASP_PUSH_M AIRBOT_FACE_OFFER_DIST_M || true
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_FACE_OFFER=1
export AIRBOT_FACE_OFFER_DIST_M=0.10
bash /home/sunrise/start_cup_seek.sh
sleep 3

# Restart mouth with canonical trigger defaults
pkill -9 -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
sleep 1
fuser -k 8011/tcp 2>/dev/null || true
: >/tmp/mouth_open_alert.log
export MOUTH_OPEN_THRESH="${MOUTH_OPEN_THRESH:-0.22}"
export MOUTH_CLOSE_THRESH="${MOUTH_CLOSE_THRESH:-0.14}"
export MOUTH_OPEN_CONFIRM_N="${MOUTH_OPEN_CONFIRM_N:-1}"
export MOUTH_HOLD_S="${MOUTH_HOLD_S:-0}"
export MOUTH_GAP_GRACE_S="${MOUTH_GAP_GRACE_S:-0.60}"
if [[ -x /home/sunrise/start_mouth_open_alert.sh ]]; then
  bash /home/sunrise/start_mouth_open_alert.sh
else
  nohup env PYTHONUNBUFFERED=1 \
    MOUTH_OPEN_THRESH="$MOUTH_OPEN_THRESH" \
    MOUTH_CLOSE_THRESH="$MOUTH_CLOSE_THRESH" \
    MOUTH_OPEN_CONFIRM_N="$MOUTH_OPEN_CONFIRM_N" \
    MOUTH_HOLD_S="$MOUTH_HOLD_S" \
    MOUTH_GAP_GRACE_S="$MOUTH_GAP_GRACE_S" \
    python3 -u /home/sunrise/mouth_open_alert.py >>/tmp/mouth_open_alert.log 2>&1 &
  echo $! >/tmp/mouth_open_alert.pid
fi
sleep 2
if [[ -x /home/sunrise/inject_mouth_overlay.sh ]]; then
  bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
fi

echo "---- processes ----"
pgrep -af 'cup_stereo_distance|mouth_open_alert' | grep -v pgrep || true

echo "---- mouth env ----"
MPID=$(cat /tmp/mouth_open_alert.pid 2>/dev/null || pgrep -f '/home/sunrise/mouth_open_alert.py' | head -1)
if [[ -n "${MPID:-}" && -r /proc/$MPID/environ ]]; then
  tr '\0' '\n' </proc/$MPID/environ | grep -E 'MOUTH_HOLD_S|MOUTH_OPEN_THRESH|MOUTH_OPEN_CONFIRM' | sort || true
fi

echo "---- cup status ----"
python3 - <<'PY'
import json,urllib.request,time
time.sleep(0.5)
try:
  d=json.load(open("/tmp/cup_seek_status.json",encoding="utf-8"))
  print("cup_phase=", d.get("phase"), "msg=", d.get("message"))
except Exception as e:
  print("cup_status_err", e)
try:
  with urllib.request.urlopen("http://127.0.0.1:8011/status", timeout=2) as r:
    s=json.load(r)
  print("mouth_status hold_s=", s.get("hold_s"), "open_thresh=", s.get("open_thresh"),
        "state=", s.get("state"), "cup_phase=", s.get("cup_phase"),
        "alert=", s.get("alert"))
except Exception as e:
  print("mouth_http_err", e)
PY

echo "---- code path ----"
grep -n 'PHASE_OFFER_FACE\|MSG_IDLE_MOUTH\|MSG_OFFER_FACE\|_resume_face_for_offer\|offer_face' \
  /home/sunrise/cup_stereo_distance.py /home/sunrise/mouth_open_alert.py \
  /home/sunrise/airbot/grasp_sequence.py | head -40

echo "---- mouth log tail ----"
tail -n 12 /tmp/mouth_open_alert.log 2>/dev/null || true
echo "---- cup log tail ----"
tail -n 12 /tmp/cup_stereo_distance.log 2>/dev/null || true

echo "==== $(date -Iseconds) deploy_disentangle_offer DONE ===="
