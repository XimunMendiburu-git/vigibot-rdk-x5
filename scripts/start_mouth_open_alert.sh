#!/usr/bin/env bash
# Start mouth-open alert node in background on RDK X5.
set -eo pipefail
NODE="${MOUTH_NODE_PATH:-$HOME/mouth_open_alert.py}"
LOG="${MOUTH_LOG_PATH:-/tmp/mouth_open_alert.log}"
PIDFILE="${MOUTH_PID_FILE:-/tmp/mouth_open_alert.pid}"

if [[ -f "$PIDFILE" ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
  echo "already running pid=$(cat "$PIDFILE")"
  exit 0
fi

set +u
source /opt/tros/humble/setup.bash
set -u

# Defaults (override via env before calling)
export MOUTH_OPEN_THRESH="${MOUTH_OPEN_THRESH:-0.38}"
export MOUTH_CLOSE_THRESH="${MOUTH_CLOSE_THRESH:-0.28}"
export MOUTH_HOLD_S="${MOUTH_HOLD_S:-3.0}"
export MOUTH_HTTP_PORT="${MOUTH_HTTP_PORT:-8011}"

nohup python3 "$NODE" >>"$LOG" 2>&1 &
echo $! >"$PIDFILE"
echo "started pid=$(cat "$PIDFILE") log=$LOG http=:${MOUTH_HTTP_PORT}"
