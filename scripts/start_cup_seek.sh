#!/usr/bin/env bash
# Start cup-seek node (mouth alert → YOLO cup → approach → grasp).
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

# Free competing motion clients (do NOT touch ESTOP, do NOT kill manual UI).
# :8014 stays up so Guide main / Cup start buttons keep working; cup_stereo_distance
# stops manual UI only when it actually needs the arm lease (approach/grasp),
# then restores it on return to idle.
pkill -f 'mouth_approach_ptp.py' 2>/dev/null || true
pkill -f 'ee_teleop_bridge.py' 2>/dev/null || true
rm -f /tmp/mouth_approach_ptp.pid /tmp/ee_teleop.pid 2>/dev/null || true
sleep 0.3

# Sticky pause from a previous cup kill can leave Face BPU dead while idle
# (no keypoints on :8000 during mouth-wait). Clear + resume before mouth phase.
if [[ -f /tmp/face_bpu_pause.flag ]]; then
  rm -f /tmp/face_bpu_pause.flag
  if [[ -x "${HOME}/resume_face_bpu.sh" ]]; then
    nohup bash "${HOME}/resume_face_bpu.sh" >/tmp/resume_face_on_cup_start.log 2>&1 &
  fi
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
# Must freeze face BPU during YOLO/grasp (1 BPU core on X5).
export CUP_FREEZE_FACE="${CUP_FREEZE_FACE:-1}"
# Keep YOLO bin loaded while waiting for mouth — avoids multi-second reload on alert.
export CUP_KEEP_YOLO_WARM="${CUP_KEEP_YOLO_WARM:-1}"
export CUP_PRELOAD_YOLO="${CUP_PRELOAD_YOLO:-1}"
export CUP_CLASS_NAMES="${CUP_CLASS_NAMES:-cup,bottle}"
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
export CUP_LEFT_MAX_HZ="${CUP_LEFT_MAX_HZ:-4}"
export CUP_MJPEG_MAX_FPS="${CUP_MJPEG_MAX_FPS:-4}"
export CUP_MJPEG_PORT="${CUP_MJPEG_PORT:-8012}"
export CUP_REQUIRE_MOUTH="${CUP_REQUIRE_MOUTH:-1}"
# Seek/lost: do not regress to mouth on brief YOLO miss mid-cycle.
export CUP_SEEK_TIMEOUT_S="${CUP_SEEK_TIMEOUT_S:-180}"
export CUP_FOUND_HOLD_S="${CUP_FOUND_HOLD_S:-90}"
export CUP_FOUND_MAX_S="${CUP_FOUND_MAX_S:-0}"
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

# AIRBOT: mouth alert → cup seek → approach → actual GRASP (not follow-only).
# Speeds / steps match manual UI reduced caps.
export AIRBOT_ENABLE="${AIRBOT_ENABLE:-1}"
export AIRBOT_AUTO_APPROACH="${AIRBOT_AUTO_APPROACH:-1}"
export AIRBOT_FOLLOW_2D="${AIRBOT_FOLLOW_2D:-1}"
export AIRBOT_FOLLOW_ONLY="${AIRBOT_FOLLOW_ONLY:-0}"
export AIRBOT_DRY_RUN="${AIRBOT_DRY_RUN:-0}"
export AIRBOT_FORCE_LIVE="${AIRBOT_FORCE_LIVE:-1}"
export AIRBOT_HOST="${AIRBOT_HOST:-192.168.25.201}"
export AIRBOT_PORT="${AIRBOT_PORT:-50071}"
export AIRBOT_CLIENT_NAME="${AIRBOT_CLIENT_NAME:-rdk-x5-cup-grab-$$}"
export AIRBOT_GRASP_Z_M="${AIRBOT_GRASP_Z_M:-0.25}"
# Stereo range gate: CENTER/PRISE when Z≈25 cm (±8 cm). ±5 was too tight after
# false CENTER entry; ±14 allowed early grab at ~40 cm.
export AIRBOT_GRASP_Z_TOL_M="${AIRBOT_GRASP_Z_TOL_M:-0.08}"
export AIRBOT_GRASP_XY_TOL_M="${AIRBOT_GRASP_XY_TOL_M:-0.04}"
# Camera-frame |Y| (height) + image |err_v| gates before PRISE.
# Live bottles sit ~6–8 cm below optical axis at Z≈25–30 cm; ±4/±6 blocked PRISE.
export AIRBOT_GRASP_HEIGHT_TOL_M="${AIRBOT_GRASP_HEIGHT_TOL_M:-0.10}"
export AIRBOT_GRASP_V_TOL="${AIRBOT_GRASP_V_TOL:-0.18}"
# Single BPU core on X5 — avoid requesting [0,1].
export CUP_BPU_CORES="${CUP_BPU_CORES:-0}"
# Need 4 consecutive Z-good frames before leaving APPROACH (more settle from far).
export AIRBOT_GRASP_CONFIRM_N="${AIRBOT_GRASP_CONFIRM_N:-4}"
# Servo/jog step rates — modest +~15% over prior Play-safe caps.
export AIRBOT_SERVO_MAX_STEP_M="${AIRBOT_SERVO_MAX_STEP_M:-0.016}"
export AIRBOT_FOLLOW_MAX_STEP_M="${AIRBOT_FOLLOW_MAX_STEP_M:-0.016}"
export AIRBOT_CART_MAX_STEP_M="${AIRBOT_CART_MAX_STEP_M:-0.018}"
export AIRBOT_Z_MIN_M="${AIRBOT_Z_MIN_M:-0.10}"
export AIRBOT_FOLLOW_GAIN="${AIRBOT_FOLLOW_GAIN:-0.55}"
export AIRBOT_SERVO_GAIN_XY="${AIRBOT_SERVO_GAIN_XY:-0.55}"
export AIRBOT_SERVO_GAIN_Z="${AIRBOT_SERVO_GAIN_Z:-0.40}"
export AIRBOT_GRIPPER_SPEED_MMS="${AIRBOT_GRIPPER_SPEED_MMS:-65}"
# Nominal push at exactly z_target; live push = base + (range − z_target).
# Base 0.35 m. MAX 0.60 keeps ~0.25 m adaptive headroom.
export AIRBOT_GRASP_PUSH_M="${AIRBOT_GRASP_PUSH_M:-0.35}"
export AIRBOT_GRASP_LIFT_M="${AIRBOT_GRASP_LIFT_M:-0.05}"
export AIRBOT_GRASP_RETREAT_M="${AIRBOT_GRASP_RETREAT_M:-0.35}"
export AIRBOT_GRASP_PUSH_MIN_M="${AIRBOT_GRASP_PUSH_MIN_M:-0.08}"
export AIRBOT_GRASP_PUSH_MAX_M="${AIRBOT_GRASP_PUSH_MAX_M:-0.60}"
# After CLOSE: offer bottle to mouth-open STORED stereo pose (~10 cm in front), HOLD, light retreat.
export AIRBOT_FACE_OFFER="${AIRBOT_FACE_OFFER:-1}"
export AIRBOT_FACE_OFFER_DIST_M="${AIRBOT_FACE_OFFER_DIST_M:-0.10}"
export AIRBOT_FACE_OFFER_TIMEOUT_S="${AIRBOT_FACE_OFFER_TIMEOUT_S:-10}"
export AIRBOT_FACE_OFFER_MAX_TRAVEL_M="${AIRBOT_FACE_OFFER_MAX_TRAVEL_M:-0.50}"
export AIRBOT_FACE_OFFER_HOLD_S="${AIRBOT_FACE_OFFER_HOLD_S:-2.5}"
export AIRBOT_FACE_OFFER_TOL_M="${AIRBOT_FACE_OFFER_TOL_M:-0.03}"
export AIRBOT_FACE_OFFER_RETREAT_M="${AIRBOT_FACE_OFFER_RETREAT_M:-0.08}"
export AIRBOT_FACE_OFFER_STALE_S="${AIRBOT_FACE_OFFER_STALE_S:-120}"
export MOUTH_FACE_POSE_PATH="${MOUTH_FACE_POSE_PATH:-/tmp/mouth_face_pose.json}"
# Grasp wall-clock settles (pure sleeps between already-blocking motions).
export AIRBOT_GRASP_SETTLE_S="${AIRBOT_GRASP_SETTLE_S:-0.12}"
export AIRBOT_GRASP_STEP_PAUSE_S="${AIRBOT_GRASP_STEP_PAUSE_S:-0.005}"
export AIRBOT_GRASP_CHUNK_M="${AIRBOT_GRASP_CHUNK_M:-0.032}"
# Approach/center wall clock (independent of YOLO seek timeout).
# Far starts need longer than ~80–90 s to finish converging.
export AIRBOT_APPROACH_TIMEOUT_S="${AIRBOT_APPROACH_TIMEOUT_S:-150}"
export AIRBOT_CENTER_TIMEOUT_S="${AIRBOT_CENTER_TIMEOUT_S:-150}"
# Named-pose / Accueil home — SDK rejects speeds < ~0.55 rad/s (see logs).
export AIRBOT_HOME_MAX_VEL="${AIRBOT_HOME_MAX_VEL:-0.80}"
export AIRBOT_HOME_ACCEL="${AIRBOT_HOME_ACCEL:-0.40}"
export AIRBOT_HOME_VEL_SCALE="${AIRBOT_HOME_VEL_SCALE:-0.65}"
# Centering: soft image tol; need N consecutive good frames before PRISE.
export AIRBOT_CENTER_FRAC_TOL="${AIRBOT_CENTER_FRAC_TOL:-0.22}"
export AIRBOT_CENTER_PX_TOL="${AIRBOT_CENTER_PX_TOL:-110}"
export AIRBOT_CENTER_CONFIRM_N="${AIRBOT_CENTER_CONFIRM_N:-4}"
export AIRBOT_CENTER_MAX_STEP_M="${AIRBOT_CENTER_MAX_STEP_M:-0.012}"
# After ≥N s in CENTER, PRISE only if already decently centered + stereo gate OK.
export AIRBOT_CENTER_GOOD_ENOUGH_S="${AIRBOT_CENTER_GOOD_ENOUGH_S:-8}"
export AIRBOT_CENTER_GOOD_ENOUGH_MAX_FRAC="${AIRBOT_CENTER_GOOD_ENOUGH_MAX_FRAC:-0.28}"
# FOV gate: still damps Z jogs off-center, but ready/grasp entry is log-only.
# |err_u/v| ≥ gate → centering only (no Z). Soft band → strongly damped Z.
export AIRBOT_APPROACH_GATE_FRAC="${AIRBOT_APPROACH_GATE_FRAC:-0.28}"
export AIRBOT_APPROACH_SOFT_FRAC="${AIRBOT_APPROACH_SOFT_FRAC:-0.16}"
export AIRBOT_APPROACH_Z_DAMP="${AIRBOT_APPROACH_Z_DAMP:-0.25}"
# Far start (Z > target+0.20 m): smaller steps + extra APPROACH confirms.
export AIRBOT_APPROACH_FAR_Z_EXTRA_M="${AIRBOT_APPROACH_FAR_Z_EXTRA_M:-0.20}"
export AIRBOT_APPROACH_FAR_STEP_SCALE="${AIRBOT_APPROACH_FAR_STEP_SCALE:-0.75}"
export AIRBOT_APPROACH_FAR_EXTRA_CONFIRM="${AIRBOT_APPROACH_FAR_EXTRA_CONFIRM:-2}"
# Lost-target: hold immediately; reverse last Z after N miss frames; no blind jog.
export AIRBOT_LOST_HOLD_FRAMES="${AIRBOT_LOST_HOLD_FRAMES:-3}"
export AIRBOT_LOST_REVERSE_FRAMES="${AIRBOT_LOST_REVERSE_FRAMES:-6}"
# Eye-in-hand: cam → TCP → base (NOT legacy base_fixed).
export AIRBOT_CAM_MODE="${AIRBOT_CAM_MODE:-tcp}"
export AIRBOT_CAM_PRESET="${AIRBOT_CAM_PRESET:-gemini_wrist_v1}"
# SX=-1: image-u (err_u>0 = droite) → jog camX avec polarité corrigée
# (évite la divergence latérale / feedback positif eye-in-hand).
export AIRBOT_CAM_SX="${AIRBOT_CAM_SX:--1.0}"
export AIRBOT_CAM_SY="${AIRBOT_CAM_SY:-1.0}"
export AIRBOT_CAM_SZ="${AIRBOT_CAM_SZ:-1.0}"
# camZ→TCPx, camX→TCPy, camY→−TCPz (optical forward = gripper approach)
# Ne pas inverser toute R_tcp_cam : polarité latérale = SX seul.
export AIRBOT_R_TCP_CAM="${AIRBOT_R_TCP_CAM:-0,0,1,1,0,0,0,-1,0}"
export PYTHONPATH="${HOME}:${HOME}/vigibot-airbot/third_party:${PYTHONPATH:-}"

# -u: crash mid-approach used to leave an empty log (fully buffered stdout).
: >"$LOG"
nohup env PYTHONUNBUFFERED=1 python3 -u "$NODE" >>"$LOG" 2>&1 &
echo $! >"$PIDFILE"
echo "started cup_seek(grab) pid=$(cat "$PIDFILE") follow_only=$AIRBOT_FOLLOW_ONLY push=${AIRBOT_GRASP_PUSH_M}m lift=${AIRBOT_GRASP_LIFT_M}m face_offer=${AIRBOT_FACE_OFFER_DIST_M}m log=$LOG"
