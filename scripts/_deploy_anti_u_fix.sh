#!/usr/bin/env bash
# Install anti-U latch hardening; restart cup seek.
set -euo pipefail
export HOME=/home/sunrise

echo "==== $(date -Iseconds) deploy_anti_u_fix BEGIN ===="

install_lf() {
  local src="$1" dst="$2"
  [ -f "$src" ] || { echo "MISSING $src"; return 1; }
  mkdir -p "$(dirname "$dst")"
  tr -d '\r' <"$src" >"${dst}.lf"
  mv "${dst}.lf" "$dst"
  echo "installed $dst"
}

mkdir -p /home/sunrise/airbot /home/sunrise/vigibot-airbot/scripts/airbot
install_lf /tmp/airbot_visual_servo.py /home/sunrise/airbot/visual_servo.py
install_lf /tmp/airbot_visual_servo.py /home/sunrise/vigibot-airbot/scripts/airbot/visual_servo.py || true

echo "==== static checks ===="
grep -q 'AIRBOT_ANTI_U_CONFIRM_N' /home/sunrise/airbot/visual_servo.py
grep -q 'anti_u_min_d_cam' /home/sunrise/airbot/visual_servo.py
grep -q 'Only record displacement after jog_tcp' /home/sunrise/airbot/visual_servo.py
grep -q 'self._servo_u_sign = 1.0' /home/sunrise/airbot/visual_servo.py
python3 -c "import ast; ast.parse(open('/home/sunrise/airbot/visual_servo.py').read()); print('SYNTAX_OK')"
echo "STATIC_OK"

echo "==== restart cup seek ===="
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
pkill -f 'cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag

bash /home/sunrise/start_cup_seek.sh
sleep 3

PID="$(cat /tmp/cup_stereo_distance.pid 2>/dev/null || true)"
echo "cup_pid=$PID"
if [ -n "${PID:-}" ] && [ -d "/proc/$PID" ]; then
  echo "CUP_RUNNING"
else
  echo "CUP_NOT_RUNNING"
  exit 1
fi

echo "==== $(date -Iseconds) deploy_anti_u_fix END ===="
