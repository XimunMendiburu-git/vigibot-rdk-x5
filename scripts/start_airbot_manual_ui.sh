#!/usr/bin/env bash
# Start AIRBOT reduced-speed manual test UI on :8014.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ ! -f "$ROOT/scripts/airbot_manual_ui.py" && -f /home/sunrise/vigibot-airbot/scripts/airbot_manual_ui.py ]]; then
  ROOT=/home/sunrise/vigibot-airbot
fi
if [[ ! -f "$ROOT/scripts/airbot_manual_ui.py" && -f /home/sunrise/airbot_manual_ui.py ]]; then
  export PYTHONPATH="/home/sunrise/vigibot-airbot/scripts:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
  NODE=/home/sunrise/airbot_manual_ui.py
else
  export PYTHONPATH="${ROOT}/scripts:${ROOT}/third_party:${PYTHONPATH:-}"
  NODE="${ROOT}/scripts/airbot_manual_ui.py"
fi

export AIRBOT_HOST="${AIRBOT_HOST:-192.168.25.201}"
export AIRBOT_PORT="${AIRBOT_PORT:-50071}"
export AIRBOT_UI_PORT="${AIRBOT_UI_PORT:-8014}"
export AIRBOT_FORCE_LIVE="${AIRBOT_FORCE_LIVE:-1}"
export AIRBOT_DRY_RUN="${AIRBOT_DRY_RUN:-0}"
export AIRBOT_UI_STEP_MM="${AIRBOT_UI_STEP_MM:-5}"
export AIRBOT_UI_STEP_MM_MAX="${AIRBOT_UI_STEP_MM_MAX:-10}"
export AIRBOT_UI_STEP_DEG="${AIRBOT_UI_STEP_DEG:-2}"
export AIRBOT_UI_CART_MAX_STEP_M="${AIRBOT_UI_CART_MAX_STEP_M:-0.010}"
export AIRBOT_UI_MIN_INTERVAL_S="${AIRBOT_UI_MIN_INTERVAL_S:-0.45}"
# Unique suffix avoids gRPC "client already registered" after fast restart.
export AIRBOT_UI_CLIENT="${AIRBOT_UI_CLIENT:-rdk-x5-manual-ui-$$}"
# Named poses (Accueil/Home/Observation/…) — slower than jog max_vel (~0.12).
export AIRBOT_HOME_MAX_VEL="${AIRBOT_HOME_MAX_VEL:-0.05}"
export AIRBOT_HOME_ACCEL="${AIRBOT_HOME_ACCEL:-0.08}"
export AIRBOT_HOME_VEL_SCALE="${AIRBOT_HOME_VEL_SCALE:-0.12}"
export AIRBOT_CAM_MODE="${AIRBOT_CAM_MODE:-tcp}"
export AIRBOT_CAM_PRESET="${AIRBOT_CAM_PRESET:-gemini_wrist_v1}"
# Match cup seeker: flip cam-X only (lateral / image-u). Keep R_tcp_cam.
export AIRBOT_CAM_SX="${AIRBOT_CAM_SX:--1.0}"
export AIRBOT_CAM_SY="${AIRBOT_CAM_SY:-1.0}"
export AIRBOT_CAM_SZ="${AIRBOT_CAM_SZ:-1.0}"
export AIRBOT_R_TCP_CAM="${AIRBOT_R_TCP_CAM:-0,0,1,1,0,0,0,-1,0}"

pkill -f 'airbot_manual_ui.py' 2>/dev/null || true
fuser -k "${AIRBOT_UI_PORT}/tcp" 2>/dev/null || true
sleep 1.0

LOG="${AIRBOT_UI_LOG:-/tmp/airbot_manual_ui.log}"
PIDFILE="${AIRBOT_UI_PID:-/tmp/airbot_manual_ui.pid}"
nohup python3 -u "$NODE" >>"$LOG" 2>&1 &
echo $! >"$PIDFILE"
echo "started airbot_manual_ui pid=$(cat "$PIDFILE") port=$AIRBOT_UI_PORT log=$LOG"
sleep 1
curl -sS --max-time 3 "http://127.0.0.1:${AIRBOT_UI_PORT}/api/status" || true
echo
