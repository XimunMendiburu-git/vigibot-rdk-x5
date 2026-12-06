#!/usr/bin/env bash
# Install cup_stereo_distance (largest-bbox pick) and restart cup seeker; keep :8014.
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_pick_largest_bbox BEGIN ===="

install_lf() {
  local src="$1" dst="$2"
  [ -f "$src" ] || { echo "MISSING $src"; return 1; }
  mkdir -p "$(dirname "$dst")"
  tr -d '\r' <"$src" >"${dst}.lf"
  mv "${dst}.lf" "$dst"
  echo "installed $dst"
}

install_lf /tmp/cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
install_lf /tmp/cup_stereo_distance.py "$AIR/scripts/cup_stereo_distance.py" || true

grep -q 'YOLO pick closest' /home/sunrise/cup_stereo_distance.py
grep -q '_area' /home/sunrise/cup_stereo_distance.py
echo "PICK_LARGEST_BBOX_OK"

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
export AIRBOT_GRASP_PUSH_M=0.39
export AIRBOT_GRASP_RETREAT_M=0.39
export AIRBOT_GRASP_Z_M=0.25
export AIRBOT_CAM_SX=-1.0
bash /home/sunrise/start_cup_seek.sh
sleep 3

echo "==== env verify ===="
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "PID=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_Z_M|AIRBOT_GRASP_PUSH_M|AIRBOT_GRASP_RETREAT_M|AIRBOT_GRASP_LIFT_M|AIRBOT_CAM_SX' | sort
echo "==== start line ===="
grep -E 'started cup_seek|push=' /tmp/cup_stereo_distance.log | tail -5 || true
echo "==== pick rule present ===="
grep -n 'YOLO pick closest\|largest bbox\|_area' /home/sunrise/cup_stereo_distance.py | head -10 || true
echo "==== ports (must keep 8014) ===="
ss -ltn | grep -E '8011|8012|8014|8000' || true
echo "==== procs ===="
pgrep -af 'cup_stereo_distance|airbot_manual_ui' | grep -v bash || true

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
sx = d.get("AIRBOT_CAM_SX")
print(f"VERIFY push={push} retreat={retreat} grasp_z={z} cam_sx={sx}")
assert push == "0.39", push
assert retreat == "0.39", retreat
assert z == "0.25", z
assert sx in ("-1.0", "-1"), sx
src = open("/home/sunrise/cup_stereo_distance.py", encoding="utf-8", errors="replace").read()
assert "YOLO pick closest" in src
assert "largest bbox area" in src or "_area" in src
print("ENV_OK PICK_OK")
PY

UI=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:8014/ || echo 000)
echo "ui8014=$UI"
echo "==== $(date -Iseconds) deploy_pick_largest_bbox DONE ===="
