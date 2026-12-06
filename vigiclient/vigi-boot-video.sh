#!/usr/bin/env bash
# Start the right video stack as soon as :8043 is up.
# Auto-detects mono (IMX219) vs stereo (SC230AI) MIPI camera.
set -u
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}
export VIGI_PORT="${VIGI_PORT:-8043}"
export VIGI_TAP_PORT="${VIGI_TAP_PORT:-8050}"
export VIGI_HW_ENCODE=0

DETECT=/usr/local/vigiclient/vigi-detect-camera.sh
ENVF=/run/vigi-camera.env

for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  if ss -ltn 2>/dev/null | grep -q ':8043'; then
    break
  fi
  sleep 1
done

# If Node already started any source, do not double-open CSI.
for _ in 1 2 3 4 5 6 7 8; do
  if pgrep -x vigi-encode-yolo >/dev/null ||
     pgrep -x vigi-encode-pose >/dev/null ||
     pgrep -x vigi-encode-x264 >/dev/null ||
     pgrep -x vigi-encode-stereo >/dev/null ||
     pgrep -af 'vigi-encode-yolo\.sh|vigi-encode-pose\.sh|vigi-encode-rdk\.sh|vigi-stereo-bridge|stereonet_model|mipi_cam' >/dev/null; then
    exit 0
  fi
  sleep 1
done

# Detect camera (writes /run/vigi-camera.env).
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

ROTATE="${VIGI_ROTATE:-180}"
# Ensure argv and env agree (C++ prefers VIGI_ROTATE when set).
export VIGI_ROTATE="$ROTATE"
KIND="${VIGI_CAM_KIND:-mono}"
W="${VIGI_ENCODE_W:-640}"
H="${VIGI_ENCODE_H:-480}"
FPS="${VIGI_ENCODE_FPS:-8}"
BR="${VIGI_ENCODE_BR:-300000}"

echo "vigi-boot-video: kind=$KIND encode=${W}x${H}@${FPS} br=$BR rot=$ROTATE" >&2

# Export cam open hints for the C++ encoder / vigi_camera.h
export VIGI_CAM_KIND VIGI_CAM_SENSOR VIGI_CAM_PIPE VIGI_CAM_INDEX
export VIGI_CAM_RAW_W VIGI_CAM_RAW_H VIGI_CAM_FPS
export VIGI_X264_PRESET="${VIGI_X264_PRESET:-veryfast}"
export VIGI_ENCODE_W="$W" VIGI_ENCODE_H="$H" VIGI_ENCODE_FPS="$FPS" VIGI_ENCODE_BR="$BR"

# Stereo module: source-0 is still one-eye x264 (stereonet = Vigibot SOURCE 3).
# Mono: same binary, higher-res / higher-bitrate profile from detect.
exec /usr/local/vigiclient/vigi-encode-rdk.sh "$W" "$H" "$FPS" "$BR" "$ROTATE"
