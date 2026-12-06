#!/bin/bash
# Video source 0 — native C++ libx264 encoder.
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}
export VIGI_HW_ENCODE=0

# Give a dying previous CSI session time to release before we open.
sleep 1

BIN=/usr/local/vigiclient/vigi-encode-x264
<<<<<<< Updated upstream
=======
LOCK=/run/vigi-encode-x264.lock
DETECT=/usr/local/vigiclient/vigi-detect-camera.sh
ENVF=/run/vigi-camera.env

>>>>>>> Stashed changes
if [[ ! -x "$BIN" ]]; then
  echo "missing $BIN — build with rebuild-x264-on-board.sh" >&2
  exit 1
fi
<<<<<<< Updated upstream
exec "$BIN" "$@"
=======

# Always refresh ceiling from detect profile so cloud CLI 30fps/1.5M cannot
# overrun a weak AIC8800 uplink (argv may still show the cloud numbers).
if [[ -x "$DETECT" ]]; then
  "$DETECT" >/dev/null || true
fi
if [[ -f "$ENVF" ]]; then
  # shellcheck disable=SC1090
  set -a
  # shellcheck disable=SC1091
  source "$ENVF"
  set +a
fi

exec 9>"$LOCK"
if ! flock -n 9; then
  echo "x264 wrapper already holding $LOCK — exit" >&2
  exit 0
fi

pid=""
cleanup() {
  if [[ -n "${pid}" ]]; then
    kill "${pid}" 2>/dev/null || true
    wait "${pid}" 2>/dev/null || true
  fi
  exit 0
}
trap cleanup TERM INT

# CLI from Vigibot cloud wins for bitrate/size (weak Wi-Fi must be able to
# request 640x480). Detect profile only fills missing args / soft caps.
W="${1:-${VIGI_ENCODE_W:-640}}"
H="${2:-${VIGI_ENCODE_H:-480}}"
FPS="${3:-${VIGI_ENCODE_FPS:-15}}"
BR="${4:-${VIGI_ENCODE_BR:-1000000}}"
ROT="${5:-180}"
KIND="${VIGI_CAM_KIND:-mono}"

# Soft ceiling from detect profile (never force a higher bitrate than CLI).
if [[ "$KIND" == "mono" ]]; then
  [[ -n "${VIGI_ENCODE_W:-}" && "$W" -gt "$VIGI_ENCODE_W" ]] && W="$VIGI_ENCODE_W"
  [[ -n "${VIGI_ENCODE_H:-}" && "$H" -gt "$VIGI_ENCODE_H" ]] && H="$VIGI_ENCODE_H"
  [[ -n "${VIGI_ENCODE_FPS:-}" && "$FPS" -gt "$VIGI_ENCODE_FPS" ]] && FPS="$VIGI_ENCODE_FPS"
  [[ -n "${VIGI_ENCODE_BR:-}" && "$BR" -gt "$VIGI_ENCODE_BR" ]] && BR="$VIGI_ENCODE_BR"
fi

# Stereo SC230AI: keep ≤640x480 (720p VPS open is flaky).
# Mono IMX219: allow up to 1280x720 for quality.
if [[ "$KIND" == "stereo" ]]; then
  if [[ "$W" -gt 640 ]]; then W=640; fi
  if [[ "$H" -gt 480 ]]; then H=480; fi
else
  if [[ "$W" -gt 1280 ]]; then W=1280; fi
  if [[ "$H" -gt 720 ]]; then H=720; fi
fi
export VIGI_CAM_KIND VIGI_CAM_SENSOR VIGI_CAM_PIPE VIGI_CAM_INDEX
export VIGI_CAM_RAW_W VIGI_CAM_RAW_H VIGI_CAM_FPS VIGI_X264_PRESET
echo "vigi-encode-rdk: kind=$KIND ${W}x${H}@${FPS} br=$BR rot=$ROT" >&2

# Free CSI from pose/yolo/stereo leftovers (Node pkill often misses children).
self=$$
while read -r p cmd; do
  [[ "$p" == "$self" ]] && continue
  case "$cmd" in
    *vigi-encode-rdk.sh*|*vigi-encode-x264\ --stdin*) ;;
    *vigi-encode-yolo*|*vigi-encode-pose*|*vigi-encode-stereo*|\
    *vigi-stereo-bridge*|*stereonet_model*|*mipi_cam_dual*|*mipi_cam\ --ros*)
      kill -15 "$p" 2>/dev/null || true
      ;;
  esac
done < <(ps -eo pid=,args=)
sleep 1
while read -r p cmd; do
  [[ "$p" == "$self" ]] && continue
  case "$cmd" in
    *vigi-encode-yolo*|*vigi-encode-pose*|*vigi-encode-stereo*|\
    *stereonet_model*|*mipi_cam*)
      kill -9 "$p" 2>/dev/null || true
      ;;
  esac
done < <(ps -eo pid=,args=)
rm -f /tmp/vigi-stereo.lock /tmp/vigi-stereo.pgid 2>/dev/null || true
sleep 2

while true; do
  if pgrep -x vigi-encode-yolo >/dev/null ||
     pgrep -x vigi-encode-pose >/dev/null ||
     pgrep -x vigi-encode-stereo >/dev/null ||
     pgrep -af 'stereonet_model|mipi_cam_dual|mipi_cam --ros' >/dev/null; then
    echo "another video owner still has CSI — x264 standby" >&2
    sleep 3
    continue
  fi
  if pgrep -x vigi-encode-x264 >/dev/null; then
    echo "x264 encoder already running" >&2
    sleep 3
    continue
  fi
  "$BIN" "$W" "$H" "$FPS" "$BR" "$ROT" &
  pid=$!
  wait "${pid}"
  pid=""
  echo "x264 encoder exited, retry in 3s" >&2
  sleep 3
done
>>>>>>> Stashed changes
