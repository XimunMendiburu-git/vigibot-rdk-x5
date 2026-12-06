#!/usr/bin/env bash
# Start Orbbec Gemini 335 (USB) color + depth for cup distance.
# Does NOT touch MIPI / Face Landmarks (CSI stays free).
set -eo pipefail

LOCK="${CUP_STEREO_LOCK:-/tmp/cup_stereo_pipeline.lock}"
PGID_FILE="${CUP_STEREO_PGID:-/tmp/cup_stereo_pipeline.pgid}"
LOG="${CUP_STEREO_LOG:-/tmp/cup_stereo_pipeline.log}"
WS="${ORBBEC_WS:-$HOME/ros2_ws}"
ROS_LOG_DIR="${ROS_LOG_DIR:-/tmp/cup-gemini-ros}"
mkdir -p "$ROS_LOG_DIR"

exec 9>"$LOCK"
if ! flock -n 9; then
  echo "gemini cup pipeline already running"
  exit 0
fi
echo $$ >"$PGID_FILE"

set +u
# shellcheck disable=SC1091
source /opt/ros/humble/setup.bash
if [[ -f /opt/tros/humble/setup.bash ]]; then
  # shellcheck disable=SC1091
  source /opt/tros/humble/setup.bash
fi
if [[ -f "$WS/install/setup.bash" ]]; then
  # shellcheck disable=SC1091
  source "$WS/install/setup.bash"
fi
set -u

# Stop previous Gemini / leftover MIPI stereonet only (keep Face Landmarks).
# pgrep returns 1 when idle — must not trip `set -o pipefail`.
pgrep -af 'orbbec_camera|gemini_330' | awk '{print $1}' | while read -r p; do
  kill -9 "$p" 2>/dev/null || true
done || true
pgrep -af 'stereonet_model_node|mipi_cam_dual_channel|start_stereo_cup_pipeline' \
  | awk '{print $1}' | while read -r p; do
  kill -9 "$p" 2>/dev/null || true
done || true
sleep 1

kids=()
cleanup() {
  for p in "${kids[@]:-}"; do
    kill "$p" 2>/dev/null || true
  done
  pgrep -af 'orbbec_camera' | awk '{print $1}' | while read -r p; do
    kill "$p" 2>/dev/null || true
  done || true
  rm -f "$PGID_FILE"
  exit 0
}
trap cleanup TERM INT EXIT

{
  echo "[$(date -Iseconds)] starting Orbbec Gemini 330/335 series"
  # Color + depth. Prefer HW align when supported by this SDK build.
  ros2 launch orbbec_camera gemini_330_series.launch.py \
    enable_color:=true \
    enable_depth:=true \
    enable_ir:=false \
    enable_point_cloud:=false \
    enable_colored_point_cloud:=false \
    log_level:=warn &
  kids+=($!)

  echo "[$(date -Iseconds)] kids=${kids[*]} — waiting"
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
