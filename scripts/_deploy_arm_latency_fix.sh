#!/usr/bin/env bash
# Install arm-lease latency fix; restart cup seek + manual UI.
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_arm_latency_fix BEGIN ===="

install_lf() {
  local src="$1" dst="$2"
  [ -f "$src" ] || { echo "MISSING $src"; return 1; }
  mkdir -p "$(dirname "$dst")"
  tr -d '\r' <"$src" >"${dst}.lf"
  mv "${dst}.lf" "$dst"
  echo "installed $dst"
}

# --- Python sources from /tmp ---
install_lf /tmp/cup_stereo_distance.py /home/sunrise/cup_stereo_distance.py
install_lf /tmp/cup_stereo_distance.py "$AIR/scripts/cup_stereo_distance.py" || true

install_lf /tmp/airbot_manual_ui.py /home/sunrise/airbot_manual_ui.py
install_lf /tmp/airbot_manual_ui.py "$AIR/scripts/airbot_manual_ui.py" || true

mkdir -p /home/sunrise/airbot "$AIR/scripts/airbot"
install_lf /tmp/airbot_driver.py /home/sunrise/airbot/driver.py
install_lf /tmp/airbot_driver.py "$AIR/scripts/airbot/driver.py" || true

install_lf /tmp/airbot_visual_servo.py /home/sunrise/airbot/visual_servo.py
install_lf /tmp/airbot_visual_servo.py "$AIR/scripts/airbot/visual_servo.py" || true

install_lf /tmp/airbot_grasp_sequence.py /home/sunrise/airbot/grasp_sequence.py
install_lf /tmp/airbot_grasp_sequence.py "$AIR/scripts/airbot/grasp_sequence.py" || true

echo "==== static checks ===="
grep -q '_prime_arm_async' /home/sunrise/cup_stereo_distance.py
grep -q 'AIRBOT_APPROACH_TIMEOUT_S' /home/sunrise/cup_stereo_distance.py
grep -q '/api/yield' /home/sunrise/cup_stereo_distance.py
grep -q 'def yield_control' /home/sunrise/airbot_manual_ui.py
grep -q '_ensure_servo' /home/sunrise/airbot/visual_servo.py
grep -q 'acquire_control' /home/sunrise/airbot/driver.py
echo "STATIC_OK"

echo "==== restart cup seek + UI ===="
# Soft-stop cup seek only first
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag

# Restart UI so /api/yield is live (yield before kill path)
if [ -x /home/sunrise/start_airbot_manual_ui.sh ]; then
  bash /home/sunrise/start_airbot_manual_ui.sh || true
else
  echo "WARN: missing start_airbot_manual_ui.sh"
fi
sleep 1

export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_AUTO_APPROACH=1
export AIRBOT_FORCE_LIVE=1
export AIRBOT_DRY_RUN=0
export AIRBOT_APPROACH_TIMEOUT_S="${AIRBOT_APPROACH_TIMEOUT_S:-45}"
bash /home/sunrise/start_cup_seek.sh
sleep 3

echo "==== verify ===="
PID=$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)
echo "cup_pid=$PID"
if [ -n "${PID:-}" ] && [ -d "/proc/$PID" ]; then
  tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_APPROACH_TIMEOUT|AIRBOT_ENABLE|AIRBOT_DRY_RUN' | sort || true
fi

echo "==== yield endpoint ===="
curl -sS --max-time 2 -X POST -H 'Content-Type: application/json' \
  -d '{}' http://127.0.0.1:8014/api/yield -w '\nyield_http=%{http_code}\n' || echo "yield_http=FAIL"

echo "==== ports / procs ===="
ss -ltn | grep -E '8011|8012|8014|8000' || true
pgrep -af 'cup_stereo_distance|airbot_manual_ui' | grep -v bash || true

echo "==== code markers ===="
grep -n '_prime_arm_async\|AIRBOT_APPROACH_TIMEOUT_S\|LATENCY alert' \
  /home/sunrise/cup_stereo_distance.py | head -20

echo "==== $(date -Iseconds) deploy_arm_latency_fix DONE ===="
