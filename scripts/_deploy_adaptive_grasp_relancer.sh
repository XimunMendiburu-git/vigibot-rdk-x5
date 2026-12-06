#!/usr/bin/env bash
# Install adaptive grasp + Relancer fix; restart cup seek; keep :8014.
set -euo pipefail
cd /home/sunrise

for f in \
  airbot/grasp_sequence.py \
  airbot/visual_servo.py \
  cup_stereo_distance.py \
  start_cup_seek.sh \
  ui_restart_pipeline.sh
do
  src="/tmp/$(basename "$f")"
  if [ ! -f "$src" ]; then
    echo "MISSING $src"
    exit 1
  fi
  tr -d '\r' < "$src" > "/home/sunrise/$f"
  if [[ "$f" == airbot/* ]]; then
    mkdir -p /home/sunrise/airbot /home/sunrise/vigibot-airbot/scripts/airbot
    cp -a "/home/sunrise/$f" "/home/sunrise/vigibot-airbot/scripts/$f"
  else
    cp -a "/home/sunrise/$f" "/home/sunrise/vigibot-airbot/scripts/$f" 2>/dev/null || true
  fi
done
chmod +x /home/sunrise/start_cup_seek.sh /home/sunrise/ui_restart_pipeline.sh

# Break stale Relancer flock if any
rm -f /tmp/ui_restart_pipeline.lock
: >/tmp/ui_restart_pipeline.lock
chmod 666 /tmp/ui_restart_pipeline.lock

echo "=== unit adaptive push ==="
PYTHONPATH=/home/sunrise:/home/sunrise/vigibot-airbot/third_party python3 - <<'PY'
from airbot.grasp_sequence import GraspSequence
class Dummy: pass
gs = GraspSequence(Dummy())  # type: ignore
gs.arm = Dummy()
for z in (0.25, 0.29, 0.31, 0.20, 0.40):
    p = gs.adaptive_push_m(z)
    print(f"range={z*100:.0f}cm → push={p*100:.1f}cm (Δ={(z-gs.z_target)*100:+.0f})")
assert abs(gs.adaptive_push_m(0.31) - 0.45) < 1e-6
assert abs(gs.adaptive_push_m(0.29) - 0.43) < 1e-6
assert abs(gs.adaptive_push_m(0.25) - 0.39) < 1e-6
print("ADAPTIVE_OK")
PY

echo "=== restart cup seek ==="
bash /home/sunrise/start_cup_seek.sh
sleep 2
PID=$(pgrep -n -f '/home/sunrise/cup_stereo_distance.py' || true)
echo "cup_pid=$PID"
if [ -n "$PID" ]; then
  tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_Z|AIRBOT_GRASP_PUSH|AIRBOT_GRASP_RETREAT|AIRBOT_CAM_SX' | sort
fi

# Ensure Relancer script mentions start_cup_seek
grep -n 'start_cup_seek' /home/sunrise/ui_restart_pipeline.sh | head -5

# Ensure UI has Relancer
curl -sS --max-time 2 http://127.0.0.1:8014/ 2>/dev/null | grep -oE 'amu-restart|Relancer' | sort -u || echo "UI down — will start"
if ! curl -sS --max-time 2 -o /dev/null http://127.0.0.1:8014/api/status; then
  bash /home/sunrise/start_airbot_manual_ui.sh || true
  sleep 2
fi
curl -sS --max-time 2 -o /dev/null -w '8014:%{http_code} 8012:%{http_code}\n' \
  http://127.0.0.1:8014/ http://127.0.0.1:8012/ || true
echo DONE
