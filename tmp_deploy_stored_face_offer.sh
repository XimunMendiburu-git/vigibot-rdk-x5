#!/usr/bin/env bash
# Stored mouth-open face pose → post-grasp offer (no re-detect). Restart mouth+cup.
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_stored_face_offer BEGIN ===="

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
install_lf /tmp/_deploy_start_cup_seek.sh /home/sunrise/start_cup_seek.sh
chmod +x /home/sunrise/start_cup_seek.sh

install_lf /tmp/_deploy_mouth_open_alert.py "$AIR/scripts/mouth_open_alert.py" || true
install_lf /tmp/_deploy_cup_stereo_distance.py "$AIR/scripts/cup_stereo_distance.py" || true
install_lf /tmp/_deploy_grasp_sequence.py "$AIR/scripts/airbot/grasp_sequence.py" || true
install_lf /tmp/_deploy_start_cup_seek.sh "$AIR/scripts/start_cup_seek.sh" || true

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

grep -q 'MOUTH_HOLD_S.*, 0.0)' /home/sunrise/mouth_open_alert.py || grep -q 'hold_s = _env_float("MOUTH_HOLD_S", 0.0)' /home/sunrise/mouth_open_alert.py
grep -q 'MOUTH_OPEN_THRESH", 0.22)' /home/sunrise/mouth_open_alert.py
grep -q 'MSG_POSE_STORED = "pose visage stockée"' /home/sunrise/cup_stereo_distance.py
grep -q 'MSG_OFFER_FACE = "offre pose stockée"' /home/sunrise/cup_stereo_distance.py
grep -q 'mouth_face_pose.json' /home/sunrise/cup_stereo_distance.py
grep -q '_snapshot_mouth_face_pose' /home/sunrise/cup_stereo_distance.py
grep -q 'get_stored_offer_pose' /home/sunrise/airbot/grasp_sequence.py
grep -q 'stored-only' /home/sunrise/airbot/grasp_sequence.py
grep -q 'AIRBOT_GRASP_PUSH_M=.*0\.35' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_FACE_OFFER_HOLD_S=.*2\.5' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_FACE_OFFER_STALE_S' /home/sunrise/start_cup_seek.sh
echo "LOCAL_MARKERS_OK"

# Stop cup + mouth
if [[ -f /tmp/cup_stereo_distance.pid ]]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
if [[ -f /tmp/mouth_open_alert.pid ]]; then
  kill "$(cat /tmp/mouth_open_alert.pid)" 2>/dev/null || true
fi
sleep 1
pkill -9 -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
pkill -9 -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/mouth_open_alert.pid \
  /tmp/cup_seek_active.flag /tmp/airbot_estop.flag \
  /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/mouth_handoff.flag \
  /tmp/mouth_face_pose.json
: >/tmp/cup_stereo_distance.log
: >/tmp/mouth_open_alert.log
fuser -k 8011/tcp 2>/dev/null || true

unset AIRBOT_GRASP_PUSH_M AIRBOT_GRASP_RETREAT_M AIRBOT_FACE_OFFER_DIST_M \
  AIRBOT_FACE_OFFER_HOLD_S AIRBOT_FACE_OFFER_STALE_S AIRBOT_FACE_OFFER || true
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_GRASP_PUSH_M=0.35
export AIRBOT_GRASP_RETREAT_M=0.35
export AIRBOT_GRASP_PUSH_MAX_M=0.60
export AIRBOT_FACE_OFFER=1
export AIRBOT_FACE_OFFER_DIST_M=0.10
export AIRBOT_FACE_OFFER_HOLD_S=2.5
export AIRBOT_FACE_OFFER_STALE_S=120
bash /home/sunrise/start_cup_seek.sh
sleep 3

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

CPID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
MPID=$(cat /tmp/mouth_open_alert.pid 2>/dev/null || true)
echo "cup_pid=$CPID mouth_pid=$MPID"
if [[ -n "${CPID:-}" && -r /proc/$CPID/environ ]]; then
  echo "---- cup env ----"
  tr '\0' '\n' </proc/$CPID/environ | grep -E 'AIRBOT_GRASP_PUSH|AIRBOT_FACE_OFFER|MOUTH_FACE_POSE' | sort || true
fi
if [[ -n "${MPID:-}" && -r /proc/$MPID/environ ]]; then
  echo "---- mouth env ----"
  tr '\0' '\n' </proc/$MPID/environ | grep -E 'MOUTH_HOLD_S|MOUTH_OPEN_THRESH|MOUTH_OPEN_CONFIRM' | sort || true
fi

python3 - <<'PY'
import json
try:
  d=json.load(open("/tmp/cup_seek_status.json",encoding="utf-8"))
  print("cup_phase=", d.get("phase"), "msg=", d.get("message"))
except Exception as e:
  print("cup_status_err", e)
print("pose_file_exists=", __import__("os").path.isfile("/tmp/mouth_face_pose.json"))
PY

echo "---- markers ----"
grep -n 'MSG_POSE_STORED\|_snapshot_mouth_face_pose\|get_stored_offer_pose\|stored-only\|offre pose stockée' \
  /home/sunrise/cup_stereo_distance.py /home/sunrise/airbot/grasp_sequence.py \
  /home/sunrise/mouth_open_alert.py | head -30

echo "---- log tails ----"
tail -n 8 /tmp/mouth_open_alert.log 2>/dev/null || true
tail -n 8 /tmp/cup_stereo_distance.log 2>/dev/null || true

echo "==== $(date -Iseconds) deploy_stored_face_offer DONE ===="
