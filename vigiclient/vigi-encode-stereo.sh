#!/usr/bin/env bash
# Source 3 — one hobot_stereonet (DStereo) visual -> libx264 -> :8043 + TAP.
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}
export VIGI_PORT="${VIGI_PORT:-8043}"
export VIGI_TAP_PORT="${VIGI_TAP_PORT:-8050}"
export ROS_LOG_DIR="${ROS_LOG_DIR:-/tmp/vigi-stereo-ros}"
mkdir -p "$ROS_LOG_DIR"

BIN=/usr/local/vigiclient/vigi-encode-stereo
LOCK=/tmp/vigi-stereo.lock
if [[ ! -x "$BIN" ]]; then
  echo "missing $BIN — rebuild-stereo-cpp-on-board.sh" >&2
  exit 1
fi

exec 9>"$LOCK"
if ! flock -n 9; then
  echo "stereo pipeline already running — skip" >&2
  # Stay alive so Node does not respawn another copy.
  while sleep 30; do
    kill -0 "$(cat /tmp/vigi-stereo.pgid 2>/dev/null)" 2>/dev/null || break
  done
  exit 0
fi
echo $$ >/tmp/vigi-stereo.pgid

# Tear down leftover stacks from previous crashes / reselects.
self=$$
while read -r pid cmd; do
  [[ "$pid" == "$self" ]] && continue
  case "$cmd" in
    *flock*|*vigi-stereo.lock*) ;;
    *vigi-encode-stereo*|*vigi-stereo-bridge*|*vigi-encode-x264\ --stdin*|\
    *stereonet_model*|*mipi_cam_dual*|*mipi_cam\ --ros*)
      kill -9 "$pid" 2>/dev/null || true
      ;;
  esac
done < <(ps -eo pid=,args=)
sleep 2

set +u
if [[ -f /opt/ros/humble/setup.bash ]]; then
  # shellcheck disable=SC1091
  source /opt/ros/humble/setup.bash
fi
if [[ -f /opt/tros/humble/setup.bash ]]; then
  # shellcheck disable=SC1091
  source /opt/tros/humble/setup.bash
elif [[ -f /opt/tros/setup.bash ]]; then
  # shellcheck disable=SC1091
  source /opt/tros/setup.bash
else
  echo "TROS setup.bash not found" >&2
  exit 1
fi
set -u

W=640
H=480
FPS=10
BR="${4:-800000}"
ROTATE="${5:-0}"
[[ "$BR" =~ ^[0-9]+$ ]] || BR=800000
[[ "$ROTATE" =~ ^-?[0-9]+$ ]] || ROTATE=0
if [[ "$BR" -gt 1500000 ]]; then
  BR=1500000
fi
export VIGI_ROTATE="$ROTATE"

kids=()
cleanup() {
  for p in "${kids[@]:-}"; do
    kill "$p" 2>/dev/null || true
  done
  pkill -f 'stereonet_model_node' 2>/dev/null || true
  pkill -f '/opt/tros/humble/lib/mipi_cam/mipi_cam' 2>/dev/null || true
  rm -f /tmp/vigi-stereo.pgid
  exit 0
}
trap cleanup TERM INT

echo "vigi-encode-stereo: single DStereo -> x264 ${W}x${H}@${FPS} br=${BR} rot=${ROTATE}" >&2

ros2 launch mipi_cam mipi_cam_dual_channel.launch.py \
  mipi_image_width:=1280 mipi_image_height:=640 \
  mipi_image_framerate:=10.0 \
  device_mode:=dual dual_combine:=1 \
  log_level:=warn &
kids+=($!)

ros2 launch hobot_stereonet stereonet_model.launch.py \
  stereo_image_topic:=/image_combine_raw \
  stereo_combine_mode:=1 \
  need_rectify:=True \
  log_level:=warn &
kids+=($!)

sleep 6

# stereonet_model.launch publishes stereonet_visual (not the web compare topic).
stdbuf -oL -eL "$BIN" "$W" "$H" "$FPS" "$BR" "$ROTATE" \
  --ros-args -r /StereoNetNode/compare_stereonet_visual:=/StereoNetNode/stereonet_visual
cleanup
