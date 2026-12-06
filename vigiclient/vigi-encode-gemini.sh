#!/usr/bin/env bash
# Orbbec Gemini 335 (UVC) → libx264 Constrained Baseline → tcp://127.0.0.1:8043
set -eu
export LD_LIBRARY_PATH=/usr/hobot/lib:/usr/lib:${LD_LIBRARY_PATH:-}

DEV="${VIGI_GEMINI_DEV:-/dev/video6}"
PORT="${VIGI_PORT:-8043}"
W="${1:-${VIGI_ENCODE_W:-320}}"
H="${2:-${VIGI_ENCODE_H:-240}}"
FPS="${3:-${VIGI_ENCODE_FPS:-5}}"
BR="${4:-${VIGI_ENCODE_BR:-100000}}"

# Hard low-band caps for phone hotspot.
[[ "$W" -gt 320 ]] && W=320
[[ "$H" -gt 240 ]] && H=240
[[ "$FPS" -gt 8 ]] && FPS=5
[[ "$BR" -gt 150000 ]] && BR=100000

LOCK=/run/vigi-encode-gemini.lock
exec 9>"$LOCK"
if ! flock -n 9; then
  echo "gemini encoder already holding $LOCK" >&2
  exit 0
fi

if [[ ! -e "$DEV" ]]; then
  echo "missing $DEV" >&2
  exit 1
fi

echo "vigi-encode-gemini: ${DEV} ${W}x${H}@${FPS} br=$BR -> :$PORT" >&2

# Prefer MJPEG capture from Gemini UVC (typical), fall back to raw yuyv.
IN_FMT="${VIGI_GEMINI_IN_FMT:-mjpeg}"

cleanup() {
  [[ -n "${pid:-}" ]] && kill "$pid" 2>/dev/null || true
  exit 0
}
trap cleanup TERM INT

while true; do
  # Wait until Node listens on video port.
  if ! ss -ltn | grep -q ":${PORT} "; then
    sleep 1
    continue
  fi
  ffmpeg -hide_banner -loglevel warning \
    -f v4l2 -input_format "$IN_FMT" -video_size "${W}x${H}" -framerate "$FPS" -i "$DEV" \
    -an -c:v libx264 -profile:v baseline -level 3.1 -pix_fmt yuv420p \
    -preset ultrafast -tune zerolatency \
    -b:v "$BR" -maxrate "$BR" -bufsize "$((BR / 2))" \
    -g "$FPS" -keyint_min "$FPS" -bf 0 -sc_threshold 0 \
    -x264-params "annexb=1:repeat-headers=1:aud=0" \
    -f h264 "tcp://127.0.0.1:${PORT}?tcp_nodelay=1" &
  pid=$!
  wait "$pid" || true
  pid=""
  echo "gemini ffmpeg exited, retry in 2s" >&2
  sleep 2
done
