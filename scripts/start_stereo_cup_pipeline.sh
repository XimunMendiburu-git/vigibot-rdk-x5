#!/usr/bin/env bash
# Start MIPI dual + hobot_stereonet for cup distance (no Vigibot x264 encode).
# Safe to re-run: flock keeps a single stack.
set -eo pipefail

LOCK="${CUP_STEREO_LOCK:-/tmp/cup_stereo_pipeline.lock}"
PGID_FILE="${CUP_STEREO_PGID:-/tmp/cup_stereo_pipeline.pgid}"
LOG="${CUP_STEREO_LOG:-/tmp/cup_stereo_pipeline.log}"
ROS_LOG_DIR="${ROS_LOG_DIR:-/tmp/cup-stereo-ros}"
mkdir -p "$ROS_LOG_DIR"

exec 9>"$LOCK"
if ! flock -n 9; then
  echo "stereo cup pipeline already running"
  exit 0
fi
echo $$ >"$PGID_FILE"

set +u
# shellcheck disable=SC1091
source /opt/ros/humble/setup.bash
# shellcheck disable=SC1091
source /opt/tros/humble/setup.bash
set -u

# Free CSI from face / mono / vigi encoders that conflict with dual MIPI.
self=$$
while read -r pid cmd; do
  [[ "$pid" == "$self" ]] && continue
  case "$cmd" in
    *cup_stereo_pipeline*|*flock*|"$LOCK"*) ;;
    *face_landmarks*|*face_landmarks_detection*|*mono2d_body*|\
    *vigi-encode-yolo*|*vigi-encode-pose*|*vigi-encode-rdk*|*vigi-encode-x264*|\
    *vigi-encode-stereo*|*vigi-stereo-bridge*|*stereonet_model*|*mipi_cam_dual*|*mipi_cam\ --ros*)
      kill -9 "$pid" 2>/dev/null || true
      ;;
  esac
done < <(ps -eo pid=,args=)
sleep 2

kids=()
cleanup() {
  for p in "${kids[@]:-}"; do
    kill "$p" 2>/dev/null || true
  done
  pkill -f 'stereonet_model_node' 2>/dev/null || true
  pkill -f '/opt/tros/humble/lib/mipi_cam/mipi_cam' 2>/dev/null || true
  rm -f "$PGID_FILE"
  exit 0
}
trap cleanup TERM INT EXIT

{
  # Prefer SC230AI dual calib (symlink if missing).
  CFG_DIR=/opt/tros/humble/lib/mipi_cam/config
  CALIB="${CUP_MIPI_CALIB:-$CFG_DIR/SC230ai_dual_calibration.yaml}"
  if [[ -f "$CALIB" && ! -f "$CFG_DIR/calib_params.yaml" ]]; then
    ln -sfn "$CALIB" "$CFG_DIR/calib_params.yaml" 2>/dev/null || \
      echo sunrise | sudo -S ln -sfn "$CALIB" "$CFG_DIR/calib_params.yaml" || true
  fi

  echo "[$(date -Iseconds)] starting mipi dual + stereonet calib=$CALIB"
  # shellcheck disable=SC2086
  ros2 launch mipi_cam mipi_cam_dual_channel.launch.py \
    mipi_image_width:=1280 mipi_image_height:=640 \
    mipi_image_framerate:=10.0 \
    device_mode:=dual dual_combine:=1 \
    mipi_camera_calibration_file_path:="$CALIB" \
    log_level:=warn &
  kids+=($!)

  # Placeholder intrinsics: 0 → stereonet uses camera_info when available.
  # Override via CUP_STEREO_FX / CUP_STEREO_BASELINE_M if board calib missing.
  FX="${CUP_STEREO_FX:-0.0}"
  BASELINE="${CUP_STEREO_BASELINE_M:-0.0}"

  ros2 launch hobot_stereonet stereonet_model.launch.py \
    stereo_image_topic:=/image_combine_raw \
    stereo_combine_mode:=1 \
    need_rectify:=True \
    publish_origin_enable:=True \
    camera_fx:="$FX" \
    baseline:="$BASELINE" \
    log_level:=warn &
  kids+=($!)

  echo "[$(date -Iseconds)] kids=${kids[*]} — waiting"
  # Keep flock held while either child lives.
  while true; do
    alive=0
    for p in "${kids[@]}"; do
      if kill -0 "$p" 2>/dev/null; then
        alive=1
        break
      fi
    done
    [[ "$alive" -eq 1 ]] || break
    sleep 2
  done
  echo "[$(date -Iseconds)] children exited — teardown"
} >>"$LOG" 2>&1

cleanup
