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
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
UDP_CFG="${FASTRTPS_DEFAULT_PROFILES_FILE:-/tmp/fastdds_udp_orbbec.xml}"
SHM_CFG=/opt/tros/humble/lib/hobot_shm/config/shm_fastdds.xml
if [[ -f "$UDP_CFG" ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE="$UDP_CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
elif [[ -f "$SHM_CFG" ]]; then
  export FASTRTPS_DEFAULT_PROFILES_FILE="$SHM_CFG"
  export RMW_FASTRTPS_USE_QOS_FROM_XML=1
  export ROS_DISABLE_LOANED_MESSAGES=0
fi

# Defaults (override via env before calling) — match start_face_landmarks_gemini.sh
export MOUTH_OPEN_THRESH="${MOUTH_OPEN_THRESH:-0.22}"
export MOUTH_CLOSE_THRESH="${MOUTH_CLOSE_THRESH:-0.14}"
export MOUTH_OPEN_CONFIRM_N="${MOUTH_OPEN_CONFIRM_N:-1}"
export MOUTH_HOLD_S="${MOUTH_HOLD_S:-0}"
export MOUTH_GAP_GRACE_S="${MOUTH_GAP_GRACE_S:-0.60}"
export MOUTH_HTTP_PORT="${MOUTH_HTTP_PORT:-8011}"

nohup python3 "$NODE" >>"$LOG" 2>&1 &
echo $! >"$PIDFILE"
echo "started pid=$(cat "$PIDFILE") log=$LOG http=:${MOUTH_HTTP_PORT}"
