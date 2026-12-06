#!/bin/bash
# Start AIRBOT EE teleop bridge on :8015 (Vigibot / HTTP).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Board layout may be /home/sunrise/vigibot-airbot or vigibot-rdk-x5
if [[ ! -d "$ROOT/scripts/airbot" && -d /home/sunrise/vigibot-airbot/scripts/airbot ]]; then
  ROOT=/home/sunrise/vigibot-airbot
fi
if [[ ! -d "$ROOT/scripts/airbot" && -d /home/sunrise/vigibot-rdk-x5/scripts ]]; then
  # airbot package may live under vigibot-airbot even if client is elsewhere
  export PYTHONPATH="/home/sunrise/vigibot-airbot/scripts:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
else
  export PYTHONPATH="${ROOT}/scripts:${ROOT}/third_party:${PYTHONPATH:-}"
fi
cd "$ROOT" 2>/dev/null || cd /home/sunrise/vigibot-airbot

export AIRBOT_HOST="${AIRBOT_HOST:-192.168.25.201}"
export AIRBOT_PORT="${AIRBOT_PORT:-50071}"
export AIRBOT_TELEOP_PORT="${AIRBOT_TELEOP_PORT:-8015}"
export AIRBOT_DRY_RUN="${AIRBOT_DRY_RUN:-0}"
export AIRBOT_FORCE_LIVE="${AIRBOT_FORCE_LIVE:-1}"
# Softer teleop for first bring-up
export AIRBOT_TELEOP_SCALE="${AIRBOT_TELEOP_SCALE:-0.5}"
export AIRBOT_TELEOP_HZ="${AIRBOT_TELEOP_HZ:-15}"

pkill -f 'ee_teleop_bridge.py' 2>/dev/null || true
sleep 0.4
exec python3 -u scripts/airbot/ee_teleop_bridge.py
