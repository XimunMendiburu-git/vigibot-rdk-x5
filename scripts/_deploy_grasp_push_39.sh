#!/usr/bin/env bash
# Deploy grasp push/retreat 0.39 m and restart cup seeker (preserve :8014).
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_grasp_push_39 BEGIN ===="

install_lf() {
  local src="$1" dst="$2"
  [ -f "$src" ] || { echo "MISSING $src"; return 1; }
  mkdir -p "$(dirname "$dst")"
  tr -d '\r' <"$src" >"${dst}.lf"
  mv "${dst}.lf" "$dst"
  echo "installed $dst"
}

install_lf /tmp/start_cup_seek.sh /home/sunrise/start_cup_seek.sh
install_lf /tmp/start_cup_seek.sh "$AIR/scripts/start_cup_seek.sh" || true
chmod +x /home/sunrise/start_cup_seek.sh

install_lf /tmp/cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
install_lf /tmp/cup_stereo_distance.py "$AIR/scripts/cup_stereo_distance.py" || true

install_lf /tmp/grasp_sequence.py /home/sunrise/airbot/grasp_sequence.py
install_lf /tmp/grasp_sequence.py "$AIR/scripts/airbot/grasp_sequence.py" || true

if [ -f /tmp/mouth_open_alert.py ]; then
  install_lf /tmp/mouth_open_alert.py /home/sunrise/mouth_open_alert.py
  install_lf /tmp/mouth_open_alert.py "$AIR/scripts/mouth_open_alert.py" || true
fi

# Sanity: defaults are 0.39
grep -q 'AIRBOT_GRASP_PUSH_M=.*0\.39' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_RETREAT_M=.*0\.39' /home/sunrise/start_cup_seek.sh
grep -q '0\.39' /home/sunrise/airbot/grasp_sequence.py
grep -q '+39 cm' /home/sunrise/cup_stereo_distance.py
echo "LOCAL_DEFAULTS_OK"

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
export AIRBOT_AUTO_APPROACH=1
export AIRBOT_FORCE_LIVE=1
export AIRBOT_DRY_RUN=0
bash /home/sunrise/start_cup_seek.sh
sleep 3

# Soft-restart mouth overlay for updated 39 cm fallback text (keep :8014)
if [ -x /home/sunrise/start_mouth_open_alert.sh ]; then
  if [ -f /tmp/mouth_open_alert.pid ]; then
    kill "$(cat /tmp/mouth_open_alert.pid)" 2>/dev/null || true
  fi
  pkill -f '/home/sunrise/mouth_open_alert.py' 2>/dev/null || true
  sleep 1
  bash /home/sunrise/start_mouth_open_alert.sh || true
  sleep 1
fi

echo "==== env verify ===="
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "PID=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_Z_M|AIRBOT_GRASP_PUSH_M|AIRBOT_GRASP_RETREAT_M|AIRBOT_GRASP_LIFT_M|AIRBOT_CAM_SX' | sort
echo "==== start line ===="
grep -E 'started cup_seek|push=' /tmp/cup_stereo_distance.log | tail -5 || true
echo "==== ports (must keep 8014) ===="
ss -ltn | grep -E '8011|8012|8014|8000' || true
echo "==== procs ===="
pgrep -af 'cup_stereo_distance|mouth_open_alert|airbot_manual_ui' | grep -v bash || true

python3 - <<'PY'
import os
pid = open("/tmp/cup_stereo_distance.pid").read().strip()
env = open(f"/proc/{pid}/environ", "rb").read().split(b"\0")
d = {}
for e in env:
    if b"=" in e:
        k, v = e.split(b"=", 1)
        d[k.decode()] = v.decode()
push = d.get("AIRBOT_GRASP_PUSH_M")
retreat = d.get("AIRBOT_GRASP_RETREAT_M")
z = d.get("AIRBOT_GRASP_Z_M")
lift = d.get("AIRBOT_GRASP_LIFT_M")
sx = d.get("AIRBOT_CAM_SX")
print(f"VERIFY push={push} retreat={retreat} grasp_z={z} lift={lift} cam_sx={sx}")
assert push == "0.39", push
assert retreat == "0.39", retreat
assert z == "0.25", z
assert lift == "0.05", lift
print("ENV_OK")
PY

echo "==== $(date -Iseconds) deploy_grasp_push_39 DONE ===="
