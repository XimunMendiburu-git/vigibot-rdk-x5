#!/usr/bin/env bash
# Install push_base 0.69 (+15 cm) and restart cup seek (keep :8014).
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_push_69 BEGIN ===="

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
install_lf /tmp/_deploy_start_cup_seek.sh /home/sunrise/start_cup_seek.sh
install_lf /tmp/_deploy_start_cup_seek.sh "$AIR/scripts/start_cup_seek.sh" || true
chmod +x /home/sunrise/start_cup_seek.sh

grep -q 'AIRBOT_GRASP_PUSH_M=.*0\.69' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_RETREAT_M=.*0\.69' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_PUSH_MAX_M=.*0\.90' /home/sunrise/start_cup_seek.sh
grep -q '0\.69' /home/sunrise/airbot/grasp_sequence.py
grep -q '0\.90' /home/sunrise/airbot/grasp_sequence.py
echo "LOCAL_DEFAULTS_OK"

python3 - <<'PY'
from airbot.grasp_sequence import GraspSequence
class _A: pass
gs = GraspSequence.__new__(GraspSequence)
import os
os.environ.pop("AIRBOT_GRASP_PUSH_M", None)
os.environ.pop("AIRBOT_GRASP_RETREAT_M", None)
os.environ.pop("AIRBOT_GRASP_PUSH_MAX_M", None)
os.environ.pop("AIRBOT_GRASP_Z_M", None)
GraspSequence.__init__(gs, _A())
assert abs(gs.push_m - 0.69) < 1e-9, gs.push_m
assert abs(gs.retreat_m - 0.69) < 1e-9, gs.retreat_m
assert abs(gs.push_max_m - 0.90) < 1e-9, gs.push_max_m
assert abs(gs.adaptive_push_m(0.25) - 0.69) < 1e-6
assert abs(gs.adaptive_push_m(0.28) - 0.72) < 1e-6
assert abs(gs.adaptive_push_m(0.40) - 0.84) < 1e-6
assert abs(gs.adaptive_push_m(0.50) - 0.90) < 1e-6  # clamped at max
print("ADAPTIVE_OK push@0.25=", gs.adaptive_push_m(0.25),
      "push@0.28=", gs.adaptive_push_m(0.28),
      "push@0.40=", gs.adaptive_push_m(0.40),
      "push@0.50=", gs.adaptive_push_m(0.50), "(max)")
PY

# Stop cup seek only — do NOT touch airbot_manual_ui / :8014
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/airbot_estop.flag

export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
# Explicit so restart always picks new base even if shell env was sticky.
export AIRBOT_GRASP_PUSH_M=0.69
export AIRBOT_GRASP_RETREAT_M=0.69
export AIRBOT_GRASP_PUSH_MAX_M=0.90
bash /home/sunrise/start_cup_seek.sh
sleep 3
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "cup_pid=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_PUSH_M|AIRBOT_GRASP_RETREAT_M|AIRBOT_GRASP_PUSH_MAX_M|AIRBOT_GRASP_Z_M' | sort
echo "==== $(date -Iseconds) deploy_push_69 DONE ===="
