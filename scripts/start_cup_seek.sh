#!/usr/bin/env bash
# Start cup-seek node (mouth trigger → stereo + YOLO → distance).
set -eo pipefail
NODE="${CUP_NODE_PATH:-$HOME/cup_stereo_distance.py}"
LOG="${CUP_LOG_PATH:-/tmp/cup_stereo_distance.log}"
PIDFILE="${CUP_PID_FILE:-/tmp/cup_stereo_distance.pid}"
# Orbbec Gemini 335 depth pipeline (USB). Legacy MIPI stereonet still available
# via CUP_STEREO_SCRIPT=$HOME/start_stereo_cup_pipeline.sh
STEREO_SCRIPT="${CUP_STEREO_SCRIPT:-$HOME/start_gemini_cup_pipeline.sh}"
ORBBEC_WS="${ORBBEC_WS:-$HOME/ros2_ws}"

if [[ -f "$PIDFILE" ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
  echo "already running pid=$(cat "$PIDFILE")"
  exit 0
fi

set +u
# shellcheck disable=SC1091
source /opt/tros/humble/setup.bash
if [[ -f "$ORBBEC_WS/install/setup.bash" ]]; then
  # shellcheck disable=SC1091
  source "$ORBBEC_WS/install/setup.bash"
fi
set -u

export ORBBEC_WS
export CUP_STEREO_SCRIPT="$STEREO_SCRIPT"
# Depth starts ONLY after YOLO sees a cup (see cup_stereo_distance.py).
export CUP_AUTO_START_STEREO="${CUP_AUTO_START_STEREO:-1}"
export CUP_FREEZE_FACE="${CUP_FREEZE_FACE:-0}"
export CUP_CLASS_NAMES="${CUP_CLASS_NAMES:-cup}"
export CUP_SCORE_TH="${CUP_SCORE_TH:-0.18}"
export CUP_CONFIRM_N="${CUP_CONFIRM_N:-1}"
export CUP_INFER_EVERY="${CUP_INFER_EVERY:-1}"
export CUP_NMS_TH="${CUP_NMS_TH:-0.50}"
export CUP_YOLO_IMAGE_TOPIC="${CUP_YOLO_IMAGE_TOPIC:-/image}"
export CUP_YOLO_IMAGE_COMPRESSED="${CUP_YOLO_IMAGE_COMPRESSED:-1}"
export CUP_LEFT_IMAGE_TOPIC="${CUP_LEFT_IMAGE_TOPIC:-/camera/color/image_raw}"
export CUP_DEPTH_TOPIC="${CUP_DEPTH_TOPIC:-/camera/depth/image_raw}"
export CUP_DEPTH_INFO_TOPIC="${CUP_DEPTH_INFO_TOPIC:-/camera/color/camera_info}"
export CUP_COLOR_COMPRESSED="${CUP_COLOR_COMPRESSED:-0}"
export CUP_MJPEG_PORT="${CUP_MJPEG_PORT:-8012}"
# Fallbacks until Gemini CameraInfo arrives
export CUP_STEREO_FX="${CUP_STEREO_FX:-450.0}"
export CUP_STEREO_FY="${CUP_STEREO_FY:-450.0}"
export CUP_STEREO_CX="${CUP_STEREO_CX:-320.0}"
export CUP_STEREO_CY="${CUP_STEREO_CY:-240.0}"
export CUP_STEREO_BASELINE_M="${CUP_STEREO_BASELINE_M:-0.08}"
export CUP_YOLO_MODEL="${CUP_YOLO_MODEL:-/opt/hobot/model/x5/basic/yolov5s_v7_640x640_nv12.bin}"
export MOUTH_TOPIC_ALERT="${MOUTH_TOPIC_ALERT:-/mouth_open_alert}"
export CUP_ALLOW_DEMO_FALLBACK="${CUP_ALLOW_DEMO_FALLBACK:-0}"
export CUP_FORCE_DEMO="${CUP_FORCE_DEMO:-0}"
export CUP_STEREO_WAIT_S="${CUP_STEREO_WAIT_S:-25}"
export CUP_DEMO_Z_M="${CUP_DEMO_Z_M:-0.85}"

nohup python3 "$NODE" >>"$LOG" 2>&1 &
echo $! >"$PIDFILE"
echo "started cup_seek pid=$(cat "$PIDFILE") log=$LOG"
